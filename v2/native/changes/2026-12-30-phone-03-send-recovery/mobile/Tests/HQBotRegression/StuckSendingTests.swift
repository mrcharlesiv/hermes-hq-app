import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct StuckSendingTests {
    // Admission survives loss of both the submit answer and the visible input ID. Like
    // authority, distinguish calls from admitted rows; receipts don't echo input IDs.
    nonisolated final class Authority: Sendable {
        let rows = Mutex<[String: JSONValue]>([:])
        let calls = Mutex<[JSONValue]>([])
        let unanswered = Mutex(false)
        let gate = AsyncStream<Void>.makeStream()
        let checkGate = AsyncStream<Void>.makeStream()
        let holdCheck = Mutex(false)
        let first = Mutex(true)
        let cancel: String
        init(cancel: String = "completed") { self.cancel = cancel }
        var submits: [JSONValue] { calls.withLock { $0 } }
        var stored: Int { rows.withLock { $0.count } }
        func answer(_ method: String, _ p: JSONValue, session: String, tip: String) async throws -> JSONValue {
            let receipt: JSONValue = ["ref": ["session_id": .string(session), "profile_id": "default"],
                                      "admission_id": "blue", "status": "terminal", "outcome": "completed"]
            switch method {
            case "session.activate", "session.resume":
                return ["session_id": .string(session), "session_key": .string(tip), "stored_session_id": .string(tip),
                        "profile": "default", "running": false, "messages": [], "info": [:], "pending": [], "queue_held": false]
            case "prompt.submit":
                guard let id = p["submission_id"]?.string, p["session_id"]?.string == session else { return [:] }
                calls.withLock { $0.append(p) }
                if p["text"]?.string != "Blue kite" {
                    rows.withLock { $0[id] = p }
                    return ["status": "started", "admission_id": p["text"] ?? "other"]
                }
                if first.withLock({ let old = $0; $0 = false; return old }) {
                    if cancel != "never" { rows.withLock { $0[id] = p } }
                    for await _ in gate.stream { break }
                    throw RPCError.connectionLost(method)
                }
                if holdCheck.withLock({ $0 }) { for await _ in checkGate.stream { break } }
                guard rows.withLock({ $0[id] == p }) else { return [:] }
                if unanswered.withLock({ $0 }) { throw RPCError.timedOut(method, after: .seconds(5)) }
                return receipt
            case "prompt.receipt":
                if holdCheck.withLock({ $0 }) { for await _ in checkGate.stream { break } }
                return p["admission_id"] == "blue" ? receipt : [:]
            case "prompt.cancel":
                if cancel == "unsupported" { throw RPCError(code: -32601, message: "Method not found", data: nil) }
                if cancel == "never" { return ["status": "terminal", "outcome": "cancelled", "execution_generation": 0] }
                return receipt
            default: return [:]
            }
        }
    }

    private func open(_ wire: Authority, _ disk: URL, moved: Bool = false, rows: [JSONValue] = [],
                      login: String? = "login-a", delay: Duration = .seconds(30)) async throws -> ChatHarness {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        let sid = h.stored, tip = moved ? "compacted" : sid
        h.setPage("24", rows: rows)
        h.client.onCall { method, p in try await wire.answer(method, p, session: sid, tip: tip) }
        let s = h.make()
        s.lostSends = LostSends(base: disk)
        s.deliveryLogin = { login }
        s.deliveryTimes = [delay]
        s.queueStash = QueueStash(base: BotsTest.tempDirectory())
        s.keepQueue()
        try #require(await h.open())
        try #require(s.runtimeSessionId == sid)
        return h
    }

    private func close(_ h: ChatHarness) {
        h.session.lostSends?.flush()
        h.session.stopObserving()
        h.session.releaseStashedQueue()
    }

    private func send(_ h: ChatHarness, _ wire: Authority, busy: Bool = false, admission: Bool = false) async throws -> String {
        let s = h.session!
        if busy {
            s.applyServerQueue(from: ["pending": [], "queue_held": false])
            await h.emit([h.event("message.start", ["admission_id": "teammate", "display_kind": "async_delegation_complete"])])
        }
        s.send("Blue kite", mode: .auto)
        try #require(await waitUntil { wire.submits.count == 1 })
        let input = try #require(wire.submits.first?["submission_id"]?.string)
        #expect(input.hasPrefix("hq-local-user-queued-inline-auto-"))
        if busy { #expect(wire.submits.first?["queued"] == true) }
        if admission {
            s.applyServerQueue(from: ["pending": [["input_id": .string(input), "admission_id": "blue", "text": "Blue kite", "status": "queued"]]])
        }
        wire.gate.continuation.finish()
        try #require(await waitUntil { h.lastUser?.delivery == .awaitingProof && s.submittingQueueId == nil && !s.deliveryWatches.isEmpty })
        #expect(h.lastUser?.isPending == false)
        return try #require(h.lastUser?.id)
    }

    @Test func startBeforeLostAnswer() async throws {
        let disk = BotsTest.tempDirectory(), wire = Authority(), h = try await open(wire, disk)
        defer { wire.gate.continuation.finish(); close(h) }
        let s = h.session!
        s.applyServerQueue(from: ["pending": [], "queue_held": false])
        await h.emit([h.event("message.start", ["admission_id": "teammate", "display_kind": "async_delegation_complete"])])
        s.send("Blue kite", mode: .auto)
        try #require(await waitUntil { wire.submits.count == 1 })
        let input = try #require(wire.submits.first?["submission_id"])
        s.applyServerQueue(from: ["pending": [["input_id": input, "admission_id": "blue", "text": "Blue kite", "status": "queued", "sequence": 1]]])
        let cold = LostSends(base: disk).entries(accountId: h.client.account.id, profile: h.profile, chatId: h.stored)
        #expect(cold.map(\.admission) == ["blue"])
        await h.emit([h.event("message.complete", ["admission_id": "teammate", "text": "Done"]),
                      h.event("message.start", ["admission_id": "blue"])])
        try #require(h.lastUser?.plainText == "Blue kite")
        #expect(h.lastUser?.isPending == false)
        wire.gate.continuation.finish()
        try #require(await waitUntil { s.submittingQueueId == nil })
        #expect(s.messages.filter { $0.role == .user }.count == 1)
        s.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { !s.deliveryHeld })
        #expect(s.messages.filter { $0.role == .user }.count == 1)
        #expect(wire.submits.count == 1 && wire.stored == 1)
        #expect(h.client.calls("prompt.receipt").count == 1)
        #expect(s.lostSends?.count(accountId: h.client.account.id) == 0)
    }

    @Test(arguments: ["lateStart", "receiptBack"]) func restoredAdmission(_ mode: String) async throws {
        let disk = BotsTest.tempDirectory(), wire = Authority(), h = try await open(wire, disk)
        let id = try await send(h, wire, busy: true, admission: true)
        let input = try #require(wire.submits.first?["submission_id"])
        if mode == "receiptBack" {
            h.client.onCall { _, _ in throw RPCError.timedOut("prompt.receipt", after: .seconds(4)) }
            h.session.deliveryTimes = [.zero]
            h.session.scheduleDeliveryChecks()
            try #require(await waitUntil { h.lastUser?.delivery == .unknown })
            #expect(h.session.lostSendEntry(id)?.gaveUp == true)
        }
        close(h)
        let next = try await open(wire, disk, moved: true)
        defer { close(next) }
        let s = next.session!
        if mode == "lateStart" {
            s.applyServerQueue(from: ["pending": [["input_id": input, "admission_id": "blue", "text": "Blue kite", "status": "queued", "sequence": 1]]])
            await next.emit([next.event("message.start", ["admission_id": "blue"])])
            #expect(s.messages.filter { $0.role == .user }.count == 1)
            s.scheduleDeliveryChecks(wake: true)
        }
        try await Task.sleep(for: .milliseconds(210))
        #expect(!s.deliveryHeld && s.lostSends?.count(accountId: next.client.account.id) == 0)
        #expect(next.client.calls("prompt.receipt").count == 1)
        #expect(wire.submits.count == 1 && wire.stored == 1)
        #expect(s.messages.filter { $0.role == .user }.count == 1 && next.lastUser?.delivery == nil)
    }

    @Test func readyBeforeSubscription() async throws {
        let wire = Authority(), h = try await open(wire, BotsTest.tempDirectory())
        defer { close(h) }
        let s = h.session!, sid = h.stored
        let id = try await send(h, wire, busy: true)
        h.client.onCall { method, _ in
            if method == "prompt.submit" {
                throw RPCError(code: 4003, message: "permission denied", data: ["reason": "permission_denied", "field": "subscription", "detail": "resume required"])
            }
            return [:]
        }
        s.deliveryTimes = [.zero]
        s.scheduleDeliveryChecks()
        try await Task.sleep(for: .milliseconds(130))
        #expect(s.deliveryHeld && s.deliveryTask != nil)
        #expect(s.lostSendEntry(id)?.replay != nil)
        h.client.onCall { method, p in try await wire.answer(method, p, session: sid, tip: sid) }
        s.reconcileUnconfirmedSends(reconnectEnd: true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(wire.stored == 1 && s.lostSendEntry(id) == nil)
        let calls = h.client.calls("prompt.submit").map(\.params)
        #expect(calls.count == 3 && calls.allSatisfy { $0 == wire.submits.first })
    }

    @Test func offlineExpiry() async throws {
        let disk = BotsTest.tempDirectory(), wire = Authority(), h = try await open(wire, disk)
        let s = h.session!, id = try await send(h, wire)
        var entry = try #require(s.lostSendEntry(id))
        entry.at = Date().addingTimeInterval(-LiveChatSession.admissionRetention + LostSends.clockSkewTolerance + 0.6)
        s.lostSends?.note(accountId: h.client.account.id, profile: h.profile, chatId: h.stored, entry: entry)
        close(h)
        let next = try await open(wire, disk)
        defer { close(next) }
        next.session.deliveryOwner = { false }
        #expect(await waitUntil(timeout: .seconds(2)) { next.lastUser?.delivery == .unknown })
        #expect(!next.session.deliveryHeld && next.session.deliveryTask == nil)
        #expect(wire.submits.count == 1 && wire.stored == 1)
    }

    @Test(arguments: ["stop", "busy"]) func boundedHolds(_ mode: String) async throws {
        let wire = Authority(), h = try await open(wire, BotsTest.tempDirectory())
        defer { close(h) }
        let s = h.session!, sid = h.stored, n = Mutex(0)
        s.stopHoldWindow = .milliseconds(90)
        s.ownerRetryInterval = .milliseconds(60)
        h.client.onCall { method, p in
            if method == "prompt.submit", mode == "busy", n.withLock({ $0 += 1; return $0 }) == 1 {
                throw LiveChatSessionTests.ownerBusyRefusal()
            }
            return try await wire.answer(method, p, session: sid, tip: sid)
        }
        if mode == "stop" {
            s.send("First")
            try #require(await waitUntil { wire.stored == 1 })
            await h.emit([h.event("message.start"), h.event("message.delta", ["text": "x"])])
            s.stop()
        }
        s.send("Next")
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 2 && h.lastUser?.isPending == false })
        #expect(wire.stored == (mode == "busy" ? 1 : 2))
        if mode == "busy" { #expect(h.client.calls("prompt.submit").first?.params == wire.submits.last) }
        #expect(s.lostSends?.count(accountId: h.client.account.id) == 0)
    }

    @Test(arguments: ["busy", "idle", "snapshot", "movedBeforeDispatch"])
    func morningAnswerWithoutVisibleInput(_ mode: String) async throws {
        let disk = BotsTest.tempDirectory(), wire = Authority()
        let h = try await open(wire, disk, moved: mode == "movedBeforeDispatch")
        let id = try await send(h, wire, busy: mode != "idle", admission: mode == "snapshot")
        var saved = try #require(h.session.lostSendEntry(id))
        #expect(saved.replay?.params == wire.submits.first)
        #expect(saved.admission == (mode == "snapshot" ? "blue" : nil))
        saved.at = Date().addingTimeInterval(-7 * 3600)
        h.session.lostSends?.note(accountId: h.client.account.id, profile: h.profile, chatId: h.stored, entry: saved)
        close(h)
        let rows: [JSONValue] = [
            ["role": "user", "content": "Blue kite", "row_id": 21, "message_uid": "copy", "timestamp": .number(saved.at.timeIntervalSince1970)],
            ["role": "assistant", "content": "Morning answer", "row_id": 22, "timestamp": .number(saved.at.timeIntervalSince1970 + 1)],
            ["role": "assistant", "content": "Later report", "row_id": 23, "timestamp": .number(Date().timeIntervalSince1970)]]
        let r = try await open(wire, disk, moved: true, rows: rows)
        defer { close(r) }
        let s = r.session!
        #expect(s.messages.last?.plainText == "Later report")
        r.client.report(.offline(reason: "Fixture"))
        try #require(await waitUntil { s.connection != .ready })
        r.client.report(.ready)
        await r.emit([r.event("message.start", ["admission_id": "other", "display_kind": "async_delegation_complete"])])
        s.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(260))
        #expect(s.messages.filter { $0.plainText == "Blue kite" }.count == 1)
        #expect(s.lostSends?.count(accountId: r.client.account.id) == 0)
        #expect(s.deliveryWatches.isEmpty)
        #expect(wire.stored == 1)
        #expect(wire.submits.count == (mode == "snapshot" ? 1 : 2))
        #expect(wire.submits.last == wire.submits.first)
        #expect(r.client.calls("prompt.receipt").count == (mode == "snapshot" ? 1 : 0))
    }

    @Test(arguments: ["moved", "foreign", "lostJournal", "gone", "signedOut", "login", "expired", "noOwner", "held", "legacy", "stop", "timeout"])
    func endOfLadder(_ mode: String) async throws {
        let wire = Authority(), disk = BotsTest.tempDirectory()
        let h = try await open(wire, disk, login: mode == "legacy" ? nil : "login-a")
        let s = h.session!
        let id = try await send(h, wire, busy: true)
        let account = h.client.account.id
        switch mode {
        case "moved": s.bindRuntime(["session_id": .string(h.stored), "session_key": "compacted"])
        case "foreign": s.resolvedStoredId = "other"
        case "lostJournal": s.lostSends?.purge(accountId: account)
        case "gone": s.chatGone = true
        case "signedOut": h.client.report(.signedOut(reason: "Fixture"))
        case "login": s.deliveryLogin = { "another" }
        case "expired":
            var entry = try #require(s.lostSendEntry(id))
            entry.at = Date().addingTimeInterval(-LiveChatSession.admissionRetention)
            s.lostSends?.note(accountId: account, profile: h.profile, chatId: h.stored, entry: entry)
        case "noOwner": s.deliveryOwner = { false }
        case "held": s.serverQueueHeld = true
        case "stop": s.stop()
        case "timeout": wire.unanswered.withLock { $0 = true }
        default: #expect(s.lostSendEntry(id)?.replay == nil)
        }
        s.deliveryTimes = [.zero]
        s.scheduleDeliveryChecks()
        try await Task.sleep(for: .milliseconds(200))
        #expect(wire.stored == 1)
        #expect(wire.submits.count == (["moved", "timeout"].contains(mode) ? 2 : 1))
        #expect(h.client.calls("prompt.receipt").isEmpty)
        if mode == "moved" {
            #expect(s.lostSendEntry(id) == nil && !s.deliveryHeld)
        } else if ["noOwner", "held"].contains(mode) {
            #expect(s.deliveryTask != nil)
            s.deliveryOwner = { true }
            if mode == "held" { s.applyQueueHeld(from: ["queue_held": false]) }
            else { s.scheduleDeliveryChecks(wake: true) }
            try await Task.sleep(for: .milliseconds(180))
            #expect(wire.submits.count == 2 && s.lostSendEntry(id) == nil)
        } else {
            #expect(h.lastUser?.delivery == .unknown)
            #expect(!s.deliveryHeld)
        }
        close(h)
        if ["legacy", "stop", "timeout"].contains(mode) {
            let next = try await open(wire, disk)
            defer { close(next) }
            #expect(next.lastUser?.delivery == .unknown)
            #expect(next.session.messages.filter { $0.role == .user }.count == 1)
            #expect(!next.session.deliveryHeld)
            #expect(next.client.calls("prompt.submit").isEmpty)
        }
    }

    @Test(arguments: [false, true]) func cancelledReadCannotStrandTheNextWake(_ timeout: Bool) async throws {
        let wire = Authority(), h = try await open(wire, BotsTest.tempDirectory())
        let gate = AsyncStream<Void>.makeStream()
        let stalled = Task { for await _ in gate.stream { break } }
        defer { gate.continuation.finish(); close(h) }
        let s = h.session!, sid = h.stored
        let id = try await send(h, wire, busy: true, admission: true)
        h.client.onCall { method, p in
            if method == "prompt.receipt" { await stalled.value }
            return try await wire.answer(method, p, session: sid, tip: sid)
        }
        if timeout { s.deliveryReadBudget = .milliseconds(90) }
        s.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { h.client.calls("prompt.receipt").count == 1 })
        if !timeout { s.deliveryTask?.cancel() }
        h.client.onCall { method, p in try await wire.answer(method, p, session: sid, tip: sid) }
        s.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(210))
        #expect(!s.deliveryReading && s.lostSendEntry(id) == nil)
        #expect(wire.stored == 1 && wire.submits.count == 1 && h.client.calls("prompt.receipt").count == 2)
    }

    @Test(arguments: ["before", "during", "after", "detached"])
    func promoteAndReturn(_ loss: String) async throws {
        let old = UserDefaults.standard.object(forKey: AllGatewaysMode.key)
        defer { UserDefaults.standard.set(old, forKey: AllGatewaysMode.key) }
        AllGatewaysMode.isOn = true
        let wire = Authority(), sid = "same-chat"
        let one = LinkedDeliveryTests.Pair.record("Garden"), two = LinkedDeliveryTests.Pair.record("Studio")
        let a = FakeGatewayClient(account: try #require(one.gatewayAccount), ready: ["session_authority": true, "heartbeat": true])
        let b = FakeGatewayClient(account: try #require(two.gatewayAccount), ready: ["session_authority": true, "heartbeat": true])
        let s = LinkedDeliveryTests.Pair.session(a, sid)
        let app = AppModel(testingThreadParent: s, cacheDirectory: BotsTest.tempDirectory())
        app.signIn.store.seedDemoAccounts([one, two])
        app.signIn.debugClientFactory = { $0.id == a.account.id ? a : b }
        app.gatewayPool.makeClient = { $0.id == a.account.id ? a : b }
        a.onCall { method, p in try await wire.answer(method, p, session: sid, tip: sid) }
        let ba = BotStore(client: a, account: a.account, cacheDirectory: BotsTest.tempDirectory(), autoStart: false)
        let bb = BotStore(client: b, account: b.account, cacheDirectory: BotsTest.tempDirectory(), autoStart: false)
        defer {
            wire.gate.continuation.finish()
            s.stopObserving(); s.abandonAwayDrain(); s.releaseStashedQueue()
            app.gatewayPool.tearDownAll(); ba.stop(); bb.stop()
        }
        app.activate(a.account, promoted: .init(account: a.account, client: a, botStore: ba, liveStatus: nil))
        app.gatewayPool.adoptDemotedPrimary(.init(account: b.account, client: b, botStore: bb, liveStatus: nil))
        app.wire(s)
        s.lostSends = LostSends(base: BotsTest.tempDirectory())
        s.queueStash = QueueStash(base: BotsTest.tempDirectory())
        s.keepQueue()
        s.deliveryTimes = [.milliseconds(150)]
        s.start()
        try #require(await waitUntil { s.openSettled })
        s.send("Blue kite", mode: .auto)
        try #require(await waitUntil { wire.submits.count == 1 })
        if loss == "before" {
            wire.gate.continuation.finish()
            try #require(await waitUntil { s.deliveryHeld })
        }
        app.activatePromoted(b.account, transfer: try #require(app.gatewayPool.takeForPromotion(accountId: b.account.id)))
        let detached = loss == "detached" ? app.gatewayPool.takeForPromotion(accountId: a.account.id) : nil
        if loss == "during" || loss == "detached" { wire.gate.continuation.finish() }
        if loss != "after" {
            try await Task.sleep(for: .milliseconds(350))
            #expect(wire.submits.count == (loss == "detached" ? 1 : 2))
            #expect(app.client === b)
        }
        let incoming = detached ?? app.gatewayPool.takeForPromotion(accountId: a.account.id)
        app.activatePromoted(a.account, transfer: try #require(incoming))
        wire.gate.continuation.finish()
        try await Task.sleep(for: .milliseconds(360))
        #expect(s.messages.filter { $0.role == .user && $0.delivery == nil && !$0.isPending }.count == 1)
        #expect(s.lostSends?.count(accountId: a.account.id) == 0)
        #expect(wire.submits.count == 2 && wire.submits.first == wire.submits.last && wire.stored == 1)
        #expect(b.calls("prompt.submit").isEmpty && b.calls("prompt.receipt").isEmpty)
    }

    @Test(arguments: ["pageFirst", "resumeFirst", "otherProfile", "slowPage", "movingReceipt"])
    func numberOutlivesHistory(_ mode: String) async throws {
        let wire = Authority(), h = try await open(wire, BotsTest.tempDirectory())
        defer { close(h) }
        let s = h.session!, sid = h.stored
        let id = try await send(h, wire, admission: mode == "movingReceipt")
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        if mode == "slowPage" {
            s.deliveryReadBudget = .milliseconds(260)
            h.client.onRest { _, _ in
                Thread.sleep(forTimeInterval: 0.42)
                return encodeJSON(["messages": []])
            }
        } else if mode == "movingReceipt" {
            h.client.onCall { method, params in
                if method == "prompt.receipt" { for await _ in gate.stream { break } }
                return try await wire.answer(method, params, session: sid, tip: sid)
            }
        } else {
            s.resolvedStoredId = nil
            let resume: JSONValue = ["session_id": .string(sid), "stored_session_id": .string(sid), "pending": []]
            if mode == "resumeFirst" { s.bindRuntime(resume) }
            s.bindDeliveryPage(HistoryPage(sessionId: "compacted", profile: mode == "otherProfile" ? "green" : h.profile,
                                           rows: [], pagination: nil, requestedLimit: 24, requestedOffset: 0, order: "latest"))
            if mode == "pageFirst" { s.bindRuntime(resume) }
        }
        s.deliveryTimes = [.zero]
        s.scheduleDeliveryChecks()
        if mode == "movingReceipt" {
            try #require(await waitUntil { !h.client.calls("prompt.receipt").isEmpty })
            s.bindRuntime(["session_id": .string(sid), "session_key": "compacted"])
            gate.continuation.finish()
        }
        try await Task.sleep(for: .milliseconds(mode == "slowPage" ? 550 : 200))
        if mode == "otherProfile" { #expect(h.lastUser?.delivery == .unknown) }
        else { #expect(s.lostSendEntry(id) == nil && h.lastUser?.delivery == nil) }
        #expect(!s.deliveryHeld && wire.stored == 1)
        #expect(wire.submits.count == (["otherProfile", "movingReceipt"].contains(mode) ? 1 : 2))
        #expect(wire.submits.first == wire.submits.last)
    }

    @Test(arguments: ["readyTwice", "compaction", "noJournal", "lostScope", "staleQueue", "noReadId"])
    func timedReader(_ mode: String) async throws {
        let wire = Authority(), h = try await open(wire, BotsTest.tempDirectory())
        defer { close(h) }
        let s = h.session!
        let id = try await send(h, wire)
        switch mode {
        case "readyTwice":
            h.client.report(.offline(reason: "Fixture"))
            try #require(await waitUntil { s.connection != .ready })
            h.client.setConnection(.ready)
            try #require(await waitUntil { s.connection == .ready })
        case "compaction": s.bindRuntime(["session_id": .string(h.stored), "session_key": "compacted"])
        case "noJournal":
            s.lostSends = nil
            s.deliveryWatches[id] = nil
            s.noteLostSend(id, memo: false)
        case "noReadId":
            s.storedSessionId = nil
            s.resolvedStoredId = nil
            s.pageSessionId = nil
            s.deliveryWatches[id] = nil
            s.noteLostSend(id, memo: false)
        case "lostScope": s.storedSessionId = "other"
        default: s.releaseStashedQueue()
        }
        if mode == "compaction" {
            s.send("Second", mode: .queue)
            s.send("Third", mode: .queue)
            #expect(wire.submits.count == 1 && s.deliveryHeld)
        }
        s.deliveryTimes = [.zero]
        s.scheduleDeliveryChecks()
        try await Task.sleep(for: .milliseconds(170))
        if mode == "readyTwice" {
            #expect(s.deliveryTask != nil && wire.submits.count == 1)
            h.client.report(.ready)
            try await Task.sleep(for: .milliseconds(180))
            #expect(wire.submits.count == 2 && s.lostSendEntry(id) == nil)
        } else if mode == "compaction" {
            await h.emit([h.event("message.start", ["admission_id": "Second"]), h.event("message.delta", ["text": "Done"]),
                          h.event("message.complete", ["admission_id": "Second", "text": "Done"]), h.event("session.info", ["running": false])])
            try await Task.sleep(for: .milliseconds(180))
            #expect(wire.submits.compactMap { $0["text"]?.string } == ["Blue kite", "Blue kite", "Second", "Third"])
            #expect(wire.stored == 3 && !s.deliveryHeld)
        } else {
            #expect(h.lastUser?.delivery == .unknown)
            if mode == "staleQueue" { #expect(s.lostSendEntry(id)?.replay != nil) }
            #expect(wire.submits.count == 1 && wire.stored == 1)
        }
    }

    @Test(arguments: ["replay-lost", "replay-kill"])
    func linkedCompaction(_ mode: String) async throws {
        let f = try await LinkedDeliveryTests.Pair(.linked, mode)
        defer { f.done() }
        f.chat.lostSends = LostSends(base: BotsTest.tempDirectory())
        f.send()
        try #require(await waitUntil { !f.calls.isEmpty && (mode == "replay-kill" || f.chat.deliveryHeld) })
        f.chat.bindRuntime(["session_id": .string(f.id), "session_key": "compacted"])
        f.gate.continuation.finish()
        try await Task.sleep(for: .milliseconds(420))
        #expect(f.rows.count == 1 && f.rows.first?.isPending == false && f.rows.first?.delivery == nil)
        #expect(f.calls.count == 2 && f.calls.first?.params == f.calls.last?.params)
        #expect(f.wire.admissions.withLock { $0.count } == 1)
    }

    @Test(arguments: ["refused", "locallyRejected"])
    func revokedDuringSubmit(_ mode: String) async throws {
        let h = try await open(Authority(), BotsTest.tempDirectory()), gate = AsyncStream<Void>.makeStream()
        defer { close(h); gate.continuation.finish() }
        let s = h.session!
        h.client.onCall { method, _ in
            if method == "prompt.submit" {
                if mode == "refused" { throw RPCError(code: 4001, message: "Session unavailable", data: nil) }
                for await _ in gate.stream { break }
                throw RPCError.notSent(.offline)
            }
            if ["session.resume", "session.activate"].contains(method) {
                for await _ in gate.stream { break }
                throw RPCError.notSent(.offline)
            }
            return [:]
        }
        s.send("Blue kite")
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 && (mode != "refused" || !s.reopeningSends.isEmpty) })
        s.deliveryOwner = { false }
        gate.continuation.finish()
        try await Task.sleep(for: .milliseconds(190))
        #expect(h.lastUser?.isPending != true)
        #expect(s.queuedMessages.map(\.text) == ["Blue kite"] && s.isQueueParked)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test(arguments: ["input", "owner", "admission"])
    func wrongCancellationProof(_ field: String) async throws {
        let wire = Authority(), h = try await open(wire, BotsTest.tempDirectory())
        defer { close(h) }
        let s = h.session!, sid = h.stored
        let id = try await send(h, wire, busy: true, admission: true)
        h.client.onCall { method, _ in
            guard method == "prompt.cancel" else { return [:] }
            return ["status": "terminal", "outcome": "completed", "admission_id": field == "admission" ? "green" : "blue",
                    "input_id": field == "input" ? "other" : (wire.submits.first?["submission_id"] ?? .null),
                    "ref": ["session_id": .string(field == "owner" ? "other" : sid), "profile_id": "default"]]
        }
        s.withdraw(id)
        try #require(await waitUntil { !s.withdrawingIds.contains(id) })
        #expect(h.client.calls("prompt.cancel").count == 1 && h.drafts.isEmpty)
        #expect(s.lostSendEntry(id)?.admission == "blue" && s.deliveryHeld)
        #expect(wire.submits.count == 1 && wire.stored == 1)
    }

    @Test(arguments: ["never", "completed", "unsupported"], [true, false])
    func takeBack(_ answer: String, _ restart: Bool) async throws {
        let wire = Authority(cancel: answer), disk = BotsTest.tempDirectory()
        var h = try await open(wire, disk)
        _ = try await send(h, wire, busy: true)
        // A restored session checks delivery immediately. Keep its answer in
        // flight until withdrawal has resolved, rather than racing that check.
        wire.holdCheck.withLock { $0 = true }
        if restart { close(h); h = try await open(wire, disk) }
        defer { wire.checkGate.continuation.finish(); close(h) }
        let s = h.session!, id = try #require(h.lastUser?.id)
        s.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { wire.submits.count == 2 })
        #expect(wire.submits.first == wire.submits.last)
        try #require(s.canWithdraw(id))
        s.withdraw(id)
        try #require(await waitUntil { !s.withdrawingIds.contains(id) })
        #expect(h.client.calls("prompt.cancel").map { $0.params["input_id"] } == [wire.submits.first?["submission_id"]])
        #expect(h.drafts.map(\.0) == (answer == "never" ? ["Blue kite"] : []))
        wire.checkGate.continuation.finish()
        if answer == "unsupported" {
            #expect(!s.canWithdraw(id))
            s.deliveryTimes = [.zero]
            s.scheduleDeliveryChecks()
            try #require(await waitUntil { h.lastUser?.delivery == .unknown })
            s.deleteUndelivered(id)
        }
        #expect(!s.deliveryHeld && s.lostSendEntry(id) == nil)
        #expect(h.lastUser?.delivery == nil)
        // Unsupported cancellation is not a receipt. Dismiss removed only our local echo.
        #expect(s.messages.filter { $0.role == .user }.count == (answer == "completed" ? 1 : 0))
        // One original call and one identical receipt lookup, never a new admission.
        #expect(wire.submits.count == 2 && wire.submits.first == wire.submits.last)
        #expect(wire.stored == (answer == "never" ? 0 : 1))
        if !restart { #expect(s.activeAdmissionId == "teammate") }
    }
}
