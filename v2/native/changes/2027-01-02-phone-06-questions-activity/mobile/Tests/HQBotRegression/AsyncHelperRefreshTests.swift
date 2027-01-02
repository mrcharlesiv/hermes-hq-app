import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

extension ActivityStoreTests {
    @Test(arguments: [false, true]) func rosterTimeoutIsNotCompletion(detached: Bool) async throws {
        let phase = Mutex(0)
        client.onCall { method, _ in
            if method == "delegation.status" { return ["active": []] }
            if method == "subagent.list" {
                if detached { throw RPCError(code: 4001, message: "detached", data: nil) }
                return ["subagents": []]
            }
            guard method == "subagent.roster" else { return [:] }
            switch phase.withLock({ value in defer { if value == 0 { value = 1 } }; return value }) {
            case 1: throw URLError(.timedOut)
            case 3: return ["sessions": []]
            default: return ["sessions": [["session_id": "s1", "subagents": 1,
                "tasks": [["subagent_id": "earlier", "status": "running"]]]]]
            }
        }
        defer { store.shutdown() }
        store.bind(runtimeId: rid, profile: "default", storedId: "s1")
        store.setVisible(runtimeId: rid, openSubagent: nil)
        try #require(await waitUntil { client.calls("subagent.roster").count >= 2 })
        await store.staleCheck()
        #expect(store.activity(rid).liveSubagents.count == 1)
        let calls = client.calls("subagent.roster").count
        phase.withLock { $0 = 2 }
        #expect(await waitUntil(timeout: .seconds(2)) { client.calls("subagent.roster").count > calls })
        #expect(store.activity(rid).liveSubagents.count == 1)
        phase.withLock { $0 = 3 }
        #expect(await waitUntil(timeout: .seconds(2)) { store.activity(rid).liveSubagents.isEmpty })
    }

    @Test func unsupportedRosterKeepsTheListOnlyContract() async throws {
        client.onCall { method, _ in
            if method == "subagent.roster" { throw RPCError(code: -32601, message: "method not found", data: nil) }
            return ["subagents": [["subagent_id": "native", "status": "running"]]]
        }
        defer { store.shutdown() }
        store.bind(runtimeId: rid, profile: "default", storedId: "s1")
        store.setVisible(runtimeId: rid, openSubagent: nil)
        try #require(await waitUntil { client.calls("subagent.list").count >= 2 })
        #expect(store.activity(rid).liveSubagents.count == 1)
        #expect(client.calls("subagent.roster").count == 1)
    }

    @Test func nativeCompletionOverridesCachedRosterCountsWithoutDroppingBackgroundWork() {
        defer { store.shutdown() }
        store.bind(runtimeId: rid, profile: "default", storedId: "s1")
        for id in ["first", "second"] { event("subagent.start", ["subagent_id": .string(id), "status": "running"]) }
        let cached = WorkingLedgerWatch.RosterWork(subagents: 2, background: 1, tasks: [
            .init(subagentId: "first", goal: "Read fixtures", status: "running", startedAt: 1),
            .init(subagentId: "second", goal: "Check fixtures", status: "running", startedAt: 2)
        ])
        event("subagent.complete", ["subagent_id": "first", "status": "completed"])
        var shown = cached.excludingHelpers(store.completedHelperIDs(profile: "default", storedId: "s1"))
        #expect(shown.subagents == 1 && shown.background == 1)
        #expect(shown.tasks.map(\.subagentId) == ["second"])
        #expect(store.completedHelperIDs(profile: "ivy", storedId: "s1").isEmpty)
        #expect(store.completedHelperIDs(profile: "default", storedId: "other").isEmpty)
        event("subagent.complete", ["subagent_id": "second", "status": "completed"])
        event("message.start", [:]) // Pruning the finished display rows must keep the tombstones.
        shown = cached.excludingHelpers(store.completedHelperIDs(profile: "default", storedId: "s1"))
        #expect(shown.subagents == 0 && shown.background == 1 && shown.tasks.isEmpty)
        #expect(SubagentRules.liveWorkPhrase(runningHelpers: shown.subagents, backgroundTasks: shown.background) == "1 background task")
    }

    @Test func earlierTurnAsyncHelpersSurviveReturnAndEndOnlyOnTheirCompletion() async throws {
        let delayed = Mutex(false)
        let (stream, release) = AsyncStream<Void>.makeStream()
        client.onCall { method, _ in
            switch method {
            case "subagent.list": return ["subagents": [], "delegations": []]
            case "delegation.status": return ["active": []]
            case "subagent.roster":
                let replay = delayed.withLock { $0 }
                if replay { for await _ in stream { break } }
                let count = replay ? 4 : 3
                return ["sessions": [["session_id": "s1", "subagents": .number(Double(count)), "background": 1,
                    "tasks": .array((0..<count).map { i in JSONValue.object([
                        "subagent_id": .string("async-\(i)"), "goal": "Check fixtures", "status": "running", "started_at": 1
                    ]) })]]]
            default: return .object([:])
            }
        }
        defer { release.finish() }
        defer { store.shutdown() }
        store.bind(runtimeId: rid, profile: "default", storedId: "s1")
        event("message.start", [:])
        for i in 0..<3 {
            event("subagent.start", ["subagent_id": .string("async-\(i)"), "goal": "Check fixtures", "status": "running"])
        }
        event("message.complete", [:])
        #expect(store.activity(rid).liveSubagents.count == 3)
        store.setVisible(runtimeId: rid, openSubagent: nil)
        #expect(await waitUntil(timeout: .seconds(2)) { !client.calls("subagent.roster").isEmpty })
        #expect(store.activity(rid).liveSubagents.count == 3, "empty turn-scoped list does not erase durable work")
        await store.staleCheck()
        #expect(store.activity(rid).liveSubagents.count == 3, "stale cleanup respects positive durable-session evidence")
        store.setAppActive(false)
        store.setAppActive(true)
        store.bind(runtimeId: "reconnected", profile: "default", storedId: "s1")
        #expect(await waitUntil(timeout: .seconds(2)) { store.activity("reconnected").liveSubagents.count == 3 })
        #expect(store.liveWorkSteps().first?.phrase == "3 helpers working")
        for i in 0..<3 {
            event("subagent.complete", ["subagent_id": .string("async-\(i)"), "status": "completed"], sid: "reconnected")
        }
        #expect(store.activity("reconnected").liveSubagents.isEmpty)
        #expect(!store.hasLiveWork(storedId: "s1"))
        // A distinct fourth child witnesses application of this specific delayed reply.
        let prior = client.calls("subagent.roster").count
        delayed.withLock { $0 = true }
        store.bind(runtimeId: "reconnected", profile: "default", storedId: "s1")
        try #require(await waitUntil(timeout: .seconds(2)) { client.calls("subagent.roster").count > prior })
        #expect(store.activity("reconnected").liveSubagents.isEmpty)
        release.finish()
        try #require(await waitUntil(timeout: .seconds(2)) { !store.activity("reconnected").liveSubagents.isEmpty })
        #expect(store.activity("reconnected").liveSubagents.map(\.id) == ["async-3"])
    }

    @Test func slowRosterIsSharedAcrossReadersOnlyForTheSameProfile() async throws {
        let (stream, release) = AsyncStream<Void>.makeStream()
        defer { release.finish(); store.shutdown() }
        client.onCall { method, _ in
            guard method == "subagent.roster" else { return [:] }
            for await _ in stream { break }
            return ["sessions": []]
        }
        let reads = HelperRosterReads(client: client)
        let tasks = ["", "default", "ivy", "ivy"].map { name in
            Task { try await reads.read(name, timeout: .seconds(1)) }
        }
        try #require(await waitUntil { client.calls("subagent.roster").count >= 2 })
        release.finish()
        for task in tasks { _ = try await task.value }
        _ = try await reads.read("ivy", timeout: .seconds(1))
        let calls = client.calls("subagent.roster")
        #expect(calls.count == 2 && calls.filter { $0.params["profile"] == "ivy" }.count == 1)
    }

    @Test func asyncHelpersEndWhenTheDurableRosterClearsEvenWithoutAnEvent() async {
        let answer = Mutex<JSONValue>(["sessions": [["session_id": "s1", "subagents": 1,
            "tasks": [["subagent_id": "owned", "status": "running", "goal": "Check fixtures"]]]]])
        client.onCall { method, _ in
            if method == "subagent.list" { return ["subagents": [], "delegations": []] }
            if method == "subagent.roster" { return answer.withLock { $0 } }
            return .object([:])
        }
        defer { store.shutdown() }
        store.bind(runtimeId: rid, profile: "default", storedId: "s1")
        store.setVisible(runtimeId: rid, openSubagent: nil)
        #expect(await waitUntil(timeout: .seconds(2)) { store.activity(rid).liveSubagents.count == 1 })
        answer.withLock { $0 = ["sessions": []] }
        #expect(await waitUntil(timeout: .seconds(2)) { store.activity(rid).liveSubagents.isEmpty })
        #expect(!store.hasLiveWork(storedId: "s1"))
        #expect(store.liveWorkSteps().isEmpty)
    }

    @Test(arguments: ["empty", "detached", "partial"], ["default", "ivy"])
    func idleChatRecoversEarlierHelpersWithoutStartingANewTurn(_ listState: String, _ profile: String) async {
        client.onCall { method, _ in
            switch method {
            case "subagent.list":
                if listState == "detached" { throw RPCError(code: 4001, message: "Session not attached", data: nil) }
                if listState == "partial" { return ["subagents": [["subagent_id": "fresh", "status": "running", "goal": "Read fixtures"]], "delegations": []] }
                return ["subagents": [], "delegations": []]
            case "subagent.roster": return ["sessions": [
                ["session_id": "other", "subagents": 1, "tasks": [["subagent_id": "foreign", "status": "running"]]],
                ["session_id": "s1", "subagents": 1, "tasks": [["subagent_id": "owned", "status": "running", "goal": "Check fixtures"]]]
            ]]
            case "delegation.status": return ["active": [["subagent_id": "owned", "status": "running"]]]
            default: return .object([:])
            }
        }
        defer { store.shutdown() }
        store.bind(runtimeId: rid, profile: profile, storedId: "s1")
        store.setVisible(runtimeId: rid, openSubagent: nil)
        let expectedIDs: Set<String> = listState == "partial" ? ["owned", "fresh"] : ["owned"]
        #expect(await waitUntil(timeout: .seconds(2)) { Set(store.activity(rid).liveSubagents.map(\.id)) == expectedIDs })
        #expect(store.liveWorkSteps().first?.phrase == (listState == "partial" ? "2 helpers working" : "1 helper working"))
        let expected: JSONValue = profile == "default" ? .object([:]) : ["profile": .string(profile)]
        #expect(client.calls("subagent.roster").first?.params == expected)
    }

    @Test(arguments: ["flight", "cached", "bad-session", "count", "bad-task", "short", "list-count", "list-null"])
    func onlyFreshIdentifiedRostersCanEndAHelper(_ mode: String) async throws {
        let reads = HelperRosterReads(client: client), gate = AsyncStream<Void>.makeStream()
        let allowEmpty = Mutex(false), calls = Mutex(0)
        defer { gate.continuation.finish(); store.shutdown() }
        let shared = mode == "flight" || mode == "cached"
        let malformedList = mode.hasPrefix("list-")
        client.onCall { method, _ in
            if method == "subagent.list" {
                if malformedList {
                    if allowEmpty.withLock({ $0 }) { return ["subagents": []] }
                    return mode == "list-count" ? ["subagents": 1] : ["subagents": [.null]]
                }
                if mode != "count" { throw RPCError(code: 4001, message: "detached", data: nil) }
                return ["subagents": []]
            }
            guard method == "subagent.roster" else { return [:] }
            let n = calls.withLock { $0 += 1; return $0 }
            if shared && n == 1 {
                if mode == "flight" { for await _ in gate.stream { break } }
                return ["sessions": []]
            }
            if malformedList || allowEmpty.withLock({ $0 }) { return ["sessions": []] }
            switch mode {
            case "bad-session": return ["sessions": [.null]]
            case "count": return ["sessions": [["session_id": "s1", "subagents": 1]]]
            case "bad-task": return ["sessions": [["session_id": "s1", "tasks": [.null]]]]
            case "short": return ["sessions": [["session_id": "s1", "subagents": 1, "tasks": []]]]
            default: throw URLError(.timedOut)
            }
        }
        store.bind(runtimeId: rid, profile: "default", storedId: "s1")
        if shared { store.helperRosterReads = reads }
        let first = Task { if shared { _ = try await reads.read("default", timeout: .seconds(3)) } }
        if shared { try #require(await waitUntil { calls.withLock { $0 } == 1 }) }
        if mode == "cached" { try await first.value }
        event("subagent.start", ["subagent_id": "H", "status": "running"])
        store.setVisible(runtimeId: rid, openSubagent: nil)
        try #require(await waitUntil { malformedList ? !client.calls("subagent.list").isEmpty : store.rosterReads > 0 })
        gate.continuation.finish()
        try await first.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(store.activity(rid).liveSubagents.map(\.id) == ["H"])
        allowEmpty.withLock { $0 = true }
        #expect(await waitUntil(timeout: .seconds(2)) { store.activity(rid).liveSubagents.isEmpty })
        #expect(malformedList ? client.calls("subagent.list").count > 1 : calls.withLock { $0 } > 1)
    }

}
