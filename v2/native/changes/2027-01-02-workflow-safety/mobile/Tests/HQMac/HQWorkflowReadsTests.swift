import Foundation
import Testing
@testable import HermesHQNative

@Suite("Workflow taps and refreshes")
@MainActor struct HQWorkflowReadsTests {
    /// Answers only when the test says so, in any order.
    @MainActor final class Desk {
        struct Ask {
            let id: String
            let run: String?
            let reply: CheckedContinuation<HQWorkflows.Detail, any Error>
        }
        var lists: [CheckedContinuation<HQWorkflows.Index, any Error>] = []
        var gets: [Ask] = []

        func reads() -> HQWorkflowReads {
            HQWorkflowReads(
                list: { try await withCheckedThrowingContinuation { self.lists.append($0) } },
                get: { item, run in
                    try await withCheckedThrowingContinuation { self.gets.append(Ask(id: item.id, run: run, reply: $0)) }
                })
        }
        func answerList() { lists.removeFirst().resume(returning: .init(bots: [], items: [item("garden"), item("market")])) }
        /// The newest request for this workflow and run.
        func answer(_ id: String, run: String? = nil, shows: String = "one") {
            guard let at = gets.lastIndex(where: { $0.id == id && $0.run == run }) else {
                Issue.record("No request for \(id) \(run ?? "-")")
                return
            }
            gets.remove(at: at).reply.resume(returning: detail(id, run: run ?? shows))
        }
        func fail(_ id: String, run: String?) {
            guard let at = gets.lastIndex(where: { $0.id == id && $0.run == run }) else { return }
            gets.remove(at: at).reply.resume(throwing: HQMacProblem(words: "No answer"))
        }
        func item(_ id: String) -> HQWorkflows.Item {
            .init(id: id, agentId: "ivy", revision: 1, enabled: true, name: id, waiting: 0, busy: false, locked: false)
        }
        func detail(_ id: String, run: String) -> HQWorkflows.Detail {
            let steps = HQWorkflows.Draft(steps: [.init(botId: "ivy", prompt: "Summarize")])
            return .init(item: item(id), definition: steps,
                         runs: [.init(id: "one", status: "done", started: 1), .init(id: "two", status: "done", started: 2)],
                         run: .init(id: run, version: 1, status: "done", step: 1, definition: steps, input: "", history: []))
        }
    }
    private func until(_ ready: () -> Bool) async throws {
        for _ in 0..<2000 where !ready() { await Task.yield() }
        try #require(ready())
    }
    /// The Garden workflow on screen, showing its first run.
    private func opened(_ desk: Desk) async throws -> HQWorkflowReads {
        let reads = desk.reads()
        let list = Task { await reads.refresh() }
        try await until { desk.lists.count == 1 }
        desk.answerList()
        await list.value
        let tap = Task { await reads.choose(.workflow(desk.item("garden"), run: nil)) }
        try await until { desk.gets.count == 1 }
        #expect(reads.pendingID == "garden")
        desk.answer("garden")
        await tap.value
        #expect(reads.detail?.run?.id == "one")
        #expect(reads.pending == nil)
        return reads
    }

    @Test(arguments: [true, false]) func aTapBeatsTheTimerInEitherOrder(timerAnswersFirst: Bool) async throws {
        let desk = Desk()
        let reads = try await opened(desk)
        let timer = Task { await reads.poll() }
        try await until { desk.gets.count == 1 }
        let tap = Task { await reads.choose(.workflow(desk.item("garden"), run: "two")) }
        try await until { desk.gets.count == 2 }
        #expect(reads.chosenRun == "two")
        desk.answer("garden", run: timerAnswersFirst ? "one" : "two")
        desk.answer("garden", run: timerAnswersFirst ? "two" : "one")
        await timer.value
        await tap.value
        #expect(reads.detail?.run?.id == "two")
        #expect(reads.chosenRun == "two")
        // The next refresh keeps the chosen run.
        let next = Task { await reads.poll() }
        try await until { desk.gets.count == 1 }
        #expect(desk.gets.first?.run == "two")
        desk.answer("garden", run: "two")
        await next.value
        #expect(reads.detail?.run?.id == "two")
    }

    @Test func neitherRefreshReplacesATapOnItsWay() async throws {
        let desk = Desk()
        let reads = try await opened(desk)
        let tap = Task { await reads.choose(.workflow(desk.item("garden"), run: "two")) }
        try await until { desk.gets.count == 1 }
        await reads.poll()
        await reads.refresh()
        #expect(desk.gets.count == 1)
        desk.answer("garden", run: "two")
        await tap.value
        #expect(reads.detail?.run?.id == "two")
    }

    @Test func theTimerLeavesASlowReadAlone() async throws {
        let desk = Desk()
        let reads = try await opened(desk)
        let slow = Task { await reads.poll() }
        try await until { desk.gets.count == 1 }
        await reads.poll()
        #expect(desk.gets.count == 1)
        desk.answer("garden", run: "one")
        await slow.value
        #expect(!reads.reading)
    }

    @Test func theNewestTapWins() async throws {
        let desk = Desk()
        let reads = desk.reads()
        let first = Task { await reads.choose(.workflow(desk.item("garden"), run: nil)) }
        try await until { desk.gets.count == 1 }
        let second = Task { await reads.choose(.workflow(desk.item("market"), run: nil)) }
        try await until { desk.gets.count == 2 }
        desk.answer("market")
        await second.value
        desk.answer("garden")
        await first.value
        #expect(reads.detail?.item.id == "market")
    }

    @Test func backDropsATapThatAnswersLate() async throws {
        let desk = Desk()
        let reads = try await opened(desk)
        let tap = Task { await reads.choose(.workflow(desk.item("garden"), run: "two")) }
        try await until { desk.gets.count == 1 }
        let back = Task { await reads.back() }
        try await until { desk.lists.count == 1 }
        #expect(reads.detail == nil)
        desk.answer("garden", run: "two")
        await tap.value
        desk.answerList()
        await back.value
        #expect(reads.detail == nil)
        #expect(reads.pending == nil)
    }

    @Test func aFailedTapStaysOnTheRunShownAndCanBeTriedAgain() async throws {
        let desk = Desk()
        let reads = try await opened(desk)
        let tap = Task { await reads.choose(.workflow(desk.item("garden"), run: "two")) }
        try await until { desk.gets.count == 1 }
        desk.fail("garden", run: "two")
        await tap.value
        #expect(!reads.error.isEmpty)
        #expect(reads.chosenRun == "one")
        await reads.poll()
        #expect(desk.gets.isEmpty)
        let again = Task { await reads.tryAgain() }
        try await until { desk.gets.count == 1 }
        #expect(desk.gets.first?.run == "two")
        desk.answer("garden", run: "two")
        await again.value
        #expect(reads.error.isEmpty)
        #expect(reads.detail?.run?.id == "two")
    }

    @Test func aReadFromBeforeAChangeNeverLandsAfterIt() async throws {
        let desk = Desk()
        let reads = try await opened(desk)
        let old = Task { await reads.choose(.workflow(desk.item("garden"), run: "two")) }
        try await until { desk.gets.count == 1 }
        reads.hold()
        desk.answer("garden", run: "two")
        await old.value
        #expect(reads.detail?.run?.id == "one")
        #expect(reads.pending == nil)
    }
}
