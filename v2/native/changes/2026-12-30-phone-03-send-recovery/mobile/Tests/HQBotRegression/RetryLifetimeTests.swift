import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct RetryLifetimeTests {
    private func open(_ root: URL, thread: Bool = false) async throws -> ChatHarness {
        let h = try ChatHarness(stored: "chat-" + UUID().uuidString, ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        let s = h.make()
        s.lostSends = LostSends(base: root)
        s.keepQueue()
        s.retryTimes = [.seconds(30)]
        if thread { s.menus.isThread = true; s.disableThreads(); s.threadHold = true }
        try #require(await h.open())
        return h
    }

    private func queued(_ root: URL) async throws -> (ChatHarness, LiveChatSession, QueuedMessage) {
        let h = try ChatHarness(stored: "chat-" + UUID().uuidString, ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        let s = h.make()
        s.lostSends = LostSends(base: root)
        s.queueStash = QueueStash(base: root)
        s.keepQueue()
        s.queueDrainFallback = .seconds(30)
        try #require(await h.open())
        let item = QueuedMessage(id: "queued-" + UUID().uuidString, text: "Blue")
        s.queuedMessages = [item]
        s.stashQueue(immediate: true)
        try #require(QueueStash.load(accountId: s.account.id, base: root)[s.layoutScope]?.items == [item])
        return (h, s, item)
    }

    @Test(arguments: [false, true]) func refusedHeadHasAnOwnerBeforeReturning(blockQueue: Bool) async throws {
        let root = BotsTest.tempDirectory(), (h, s, item) = try await queued(root)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish(); s.stopObserving() }
        h.client.onCall { method, _ in
            guard method == "prompt.submit" else { return [:] }
            for await _ in gate.stream { break }
            throw RPCError(code: 4090, message: "queue_full", data: nil)
        }
        s.drainQueueHead()
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        let account = s.account.id, input = "hq-" + item.bubbleID
        try #require(LostSends(base: root).contains(accountId: account, submission: input))
        if blockQueue {
            let dir = QueueStash.file(accountId: account, base: root).deletingLastPathComponent()
            try FileManager.default.removeItem(at: dir)
            try Data().write(to: dir)
        }
        gate.continuation.finish()
        try #require(await waitUntil { !s.isRunning })
        let cold = LostSends(base: root)
        let parked = QueueStash.load(accountId: account, base: root)[s.layoutScope]?.items ?? []
        #expect(parked == (blockQueue ? [] : [item]))
        #expect(cold.contains(accountId: account, submission: input) == blockQueue)
        let next = h.make()
        next.lostSends = cold
        next.queueStash = QueueStash(base: root)
        next.keepQueue()
        next.restoreLostSends()
        #expect(next.queueCardMessages.count + next.messages.filter { $0.role == .user }.count == 1)
    }

    /// Two live copies of one chat: only one of them keeps the queue. The other one's accepted message still leaves the journal.
    @Test func anAcceptedSendIsSettledWhileAnotherLiveChatKeepsTheQueue() async throws {
        let root = BotsTest.tempDirectory(), (h, first, item) = try await queued(root)
        first.parkQueue()
        defer { first.stopObserving() }
        let second = h.make()
        second.lostSends = first.lostSends
        second.queueStash = first.queueStash
        second.keepQueue()
        second.deliveryLogin = { "fixture-login" }
        defer { second.stopObserving() }
        try #require(await h.open())
        try #require(first.queueStash.owns(accountId: first.account.id, scope: first.layoutScope, owner: first))
        h.client.onCall { method, _ in method == "prompt.submit" ? ["status": "started", "admission_id": "ok"] : [:] }
        second.send("Green")
        try #require(await waitUntil { second.acceptedSends == 1 })
        #expect(await waitUntil { LostSends(base: root).count(accountId: second.account.id) == 0 })
        // The other chat's waiting message is untouched.
        #expect(QueueStash.load(accountId: first.account.id, base: root)[first.layoutScope]?.items == [item])
    }

    @Test func busyReceiptRetiresTheParkedCopy() async throws {
        let root = BotsTest.tempDirectory()
        let h = try ChatHarness(stored: "chat-" + UUID().uuidString, ready: ["session_authority": true])
        h.setPage("24", rows: [])
        let s = h.make()
        s.lostSends = LostSends(base: root)
        s.queueStash = QueueStash(base: root)
        s.keepQueue()
        try #require(await h.open())
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish(); s.stopObserving() }
        s.applyServerQueue(from: ["pending": [], "queue_held": false])
        await h.emit([h.event("message.start", ["admission_id": "running"]), h.event("message.delta", ["text": "Thinking"])])
        h.client.onCall { method, params in
            guard method == "prompt.submit" else { return [:] }
            for await _ in gate.stream { break }
            return ["status": "queued", "admission_id": "held", "input_id": params["submission_id"] ?? .null]
        }
        s.queuesNextSend = true
        s.send("Blue", mode: .queue)
        let item = try #require(s.queuedMessages.first)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        try #require(s.submittingQueueId == item.id)
        s.queueStash.flush()
        gate.continuation.finish()
        try #require(await waitUntil { s.submittingQueueId == nil })
        try #require(s.queuedMessages.isEmpty && s.isServerQueueItem("held"))
        let other = try ChatHarness(stored: h.stored, ready: ["heartbeat": true])
        let input = "hq-" + item.bubbleID
        let history: [JSONValue] = [
            ["role": "user", "content": "Blue", "row_id": 12, "input_id": .string(input)],
            ["role": "assistant", "content": "Done.", "row_id": 13, "finish_reason": "stop"]
        ]
        other.setPage("24", rows: history)
        other.setPage("120", rows: history)
        let cold = other.make()
        defer { cold.stopObserving() }
        cold.lostSends = LostSends(base: root)
        cold.queueStash = QueueStash(base: root)
        cold.keepQueue()
        #expect(cold.queuedMessages.isEmpty)
        #expect(QueueStash.load(accountId: s.account.id, base: root)[s.layoutScope] == nil)
        #expect(cold.lostSends?.count(accountId: s.account.id) == 0)
        try #require(await other.open())
        #expect(cold.messages.filter { $0.role == .user && $0.plainText == "Blue" }.count == 1)
        #expect(cold.queueCardMessages.isEmpty)
        other.client.onCall { _, _ in ["status": "streaming", "user_row_id": 14] }
        cold.send("Green")
        try #require(await waitUntil { !other.client.calls("prompt.submit").isEmpty })
        #expect(other.client.calls("prompt.submit").map { $0.params["text"]?.string } == ["Green"])
    }

    @Test func failedJournalDoesNotDispatchOrRetireTheQueue() async throws {
        let root = BotsTest.tempDirectory(), (h, s, item) = try await queued(root)
        defer { s.stopObserving() }
        try Data().write(to: LostSends.file(accountId: s.account.id, base: root).deletingLastPathComponent())
        h.client.onCall { _, _ in ["status": "started", "admission_id": "wrong"] }
        s.drainQueueHead()
        try #require(await waitUntil { !s.isRunning || !h.client.calls("prompt.submit").isEmpty })
        try await Task.sleep(for: .milliseconds(400))
        #expect(h.client.calls("prompt.submit").isEmpty)
        #expect(QueueStash.load(accountId: s.account.id, base: root)[s.layoutScope]?.items == [item])
    }

    @Test func failedEncodingKeepsTheLastGoodJournal() {
        let root = BotsTest.tempDirectory(), lost = LostSends(base: root)
        lost.note(accountId: "demo", profile: "ivy", chatId: "chat", entry: .init(id: "first", text: "Blue", at: Date()))
        #expect(lost.flush(accountId: "demo"))
        lost.note(accountId: "demo", profile: "ivy", chatId: "chat", entry: .init(id: "bad", text: "Green", at: Date(timeIntervalSince1970: .infinity)))
        #expect(!lost.flush(accountId: "demo"))
        #expect(LostSends(base: root).contains(accountId: "demo", submission: "hq-first"))
    }

    @Test func failedRevocationPreservesWordsWithoutWritePermission() throws {
        let root = BotsTest.tempDirectory(), lost = LostSends(base: root)
        let replay = LostSends.Entry.Replay(account: "demo", login: "one", profile: "ivy", target: "chat", params: ["text": "Blue"])
        let entry = LostSends.Entry(id: "first", text: "Blue", at: Date(), ordinary: true, replay: replay)
        try #require(lost.note(accountId: "demo", profile: "ivy", chatId: "chat", entry: entry, immediate: true))
        lost.note(accountId: "demo", profile: "ivy", chatId: "chat", entry: .init(id: "bad", text: "Green", at: Date(timeIntervalSince1970: .infinity)))
        lost.revokeReplay(accountId: "demo", profile: "ivy", chatId: "chat")
        let cold = LostSends(base: root)
        let saved = try #require(cold.first(accountId: "demo", profile: "ivy", chatId: "chat"))
        #expect(saved.text == "Blue" && saved.replay == nil)
        cold.clear(accountId: "demo", profile: "ivy", chatId: "chat", input: saved.submission)
        #expect(LostSends(base: root).count(accountId: "demo") == 0)
    }

    @Test func temporaryDispatchCannotEvictUnresolvedMessages() async throws {
        let root = BotsTest.tempDirectory(), h = try await open(root), s = h.session!
        defer { clean(s) }
        let lost = try #require(s.lostSends)
        let ids = (0..<20).map { "waiting-\($0)" }
        for id in ids {
            lost.note(accountId: s.account.id, profile: h.profile, chatId: h.stored,
                      entry: .init(id: id, text: "Blue", at: Date(), ordinary: true, gaveUp: true))
        }
        lost.flush()
        h.client.onCall { _, _ in ["status": "started", "admission_id": "ok"] }
        s.send("Green")
        try #require(await waitUntil { s.acceptedSends == 1 })
        #expect(h.lastUser?.error == nil)
        #expect(LostSends(base: root).entries(accountId: s.account.id, profile: h.profile, chatId: h.stored).map(\.id) == ids)
    }

    private func clean(_ s: LiveChatSession) {
        s.stopObserving()
        s.abandonAwayDrain()
        s.releaseStashedQueue()
        s.queueStash.purge(accountId: s.account.id)
        s.queueStash.flush()
    }

    private func disk(_ s: LiveChatSession) -> [QueuedMessage] {
        QueueStash.load(accountId: s.account.id)[s.layoutScope]?.items ?? []
    }

    // Simulate process death without running the old chat's background flush or close hooks.
    private func relaunch(_ h: ChatHarness, root: URL, id: String, parked: Bool) async throws -> LiveChatSession {
        let old = h.session!, client = h.client
        h.cache.save(old.messages, meta: [:], account: old.account.id, profile: h.profile, storedId: h.stored)
        h.cache.flush()
        let count = client.calls("prompt.submit").count
        let runtime = try #require(old.runtimeSessionId)
        client.onCall { method, _ in
            if method == "session.activate" || method == "session.resume" { return ["session_id": .string(runtime), "running": false] }
            return [:]
        }
        let next = h.make()
        next.lostSends = LostSends(base: root)
        next.queueStash = QueueStash()
        next.keepQueue()
        #expect(next.queuedMessages.count == (parked ? 1 : 0))
        try #require(await h.open())
        next.scheduleDeliveryChecks(wake: true)
        next.drainQueueHead()
        try await Task.sleep(for: .milliseconds(90))
        #expect(next.sendRetries.isEmpty)
        #expect(client.calls("prompt.submit").count == count)
        let users = next.messages.filter { $0.role == .user }
        #expect(users.count + next.queueCardMessages.count == 1)
        #expect(!users.contains { $0.delivery == .notSubmitted })
        if parked {
            #expect(next.isQueueParked)
            #expect(next.queueCardMessages.first?.bubbleID == id)
            #expect(next.queueCardMessages.first?.text == "Blue")
        } else {
            #expect(next.queueCardMessages.isEmpty)
            #expect(next.lostSends?.first(accountId: old.account.id, profile: h.profile, chatId: h.stored)?.submission == "hq-" + id)
        }
        return next
    }

    @Test(arguments: ["waiting", "exhausted", "cutoff", "ambiguous", "overlap"])
    func killAtRetryBoundary(_ phase: String) async throws {
        let root = BotsTest.tempDirectory(), h = try await open(root), s = h.session!, client = h.client
        let gate = AsyncStream<Void>.makeStream()
        defer { clean(s); gate.continuation.finish() }
        if phase == "exhausted" { s.retryTimes = [.milliseconds(40)] }
        client.onCall { method, _ in
            guard method == "prompt.submit" else { return [:] }
            if client.calls(method).count == 1 || phase == "exhausted" { throw RPCError.notSent(.offline) }
            if phase != "ambiguous" { for await _ in gate.stream { break } }
            throw RPCError.connectionLost(method)
        }
        let quote = try #require(ReplyTarget(author: .assistant, text: "Kite", messageId: "kite", rowId: 7, markdown: "> Kite"))
        s.send("Blue", mode: .queue, reply: quote)
        try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted })
        let id = try #require(h.lastUser?.id)
        let parked = phase == "waiting" || phase == "exhausted"
        if phase == "exhausted" { try #require(await waitUntil { !s.retryHeld }) }
        if !parked {
            s.scheduleDeliveryChecks(wake: true)
            try #require(await waitUntil { client.calls("prompt.submit").count == 2 })
            if phase == "ambiguous" { try #require(await waitUntil { h.lastUser?.error != nil }) }
            #expect(disk(s).isEmpty)
            if phase == "overlap" {
                // Snapshot between the journal commit and the previous queue file's removal.
                let item = QueuedMessage(id: String(id.dropFirst("local-user-".count)), text: "Blue", reply: quote)
                QueueStash.shared.update(accountId: s.account.id, scope: s.layoutScope, profile: s.profile, owner: s, items: [item], parked: true)
                QueueStash.shared.flush()
                #expect(disk(s).count == 1)
            }
        }
        let next = try await relaunch(h, root: root, id: id, parked: parked)
        defer { clean(next) }
        if phase == "overlap" { #expect(disk(next).isEmpty) }
        if parked { #expect(next.queueCardMessages.first?.reply == quote) }
    }

    @Test(arguments: ["first", "retry", "missing", "abandon"])
    func uploadIsDurableBeforeDispatch(_ phase: String) async throws {
        let root = BotsTest.tempDirectory(), h = try await open(root), s = h.session!, client = h.client
        let center = AttachmentCenter(account: s.account, client: client)
        center.debugReset(); AttachmentCenter.debugRegister(center); center.debugSetConnectionReady(false)
        let file = UUID().uuidString, gate = AsyncStream<Void>.makeStream()
        defer { clean(s); gate.continuation.finish(); center.staging.remove(file) }
        _ = try center.staging.write(Data("abc".utf8), id: file, name: "kite.jpg")
        let a = DraftAttachment(id: file, kind: .image, name: "kite.jpg", localFile: "\(file)/kite.jpg", byteSize: 3,
                                pixelWidth: 30, pixelHeight: 40, typeIdentifier: "public.jpeg", upload: .waiting)
        center.add(a, scope: s.draftScope, profile: s.profile)
        client.onCall { method, _ in
            if method == "image.attach_bytes" {
                if phase != "first" && client.calls(method).count == 1 { throw RPCError.connectionLost(method) }
                for await _ in gate.stream { break }
                return ["attached": true, "path": "/sample/kite.jpg", "mime": "image/jpeg"]
            }
            return [:]
        }
        s.send("Blue", attachments: center.takeForSend(s.draftScope).attachments)
        if phase != "first" {
            try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted })
            s.scheduleDeliveryChecks(wake: true)
        }
        try #require(await waitUntil { client.calls("image.attach_bytes").count == (phase == "first" ? 1 : 2) })
        let id = try #require(h.lastUser?.id)
        s.stopObserving(); s.flushChanges()
        #expect(s.drainingAway)
        if phase == "abandon" {
            s.abandonAwayDrain(); gate.continuation.finish()
            try await Task.sleep(for: .milliseconds(80))
            #expect(client.calls("prompt.submit").isEmpty)
            #expect(h.drafts.isEmpty)
        }
        if phase == "missing" { try FileManager.default.removeItem(at: #require(center.staging.url(for: a))) }
        let next = try await relaunch(h, root: root, id: id, parked: true)
        defer { clean(next) }
        #expect(next.queuedMessages.first?.attachments.first?.id == file)
        let fresh = AttachmentCenter(account: s.account, client: client)
        fresh.debugSetConnectionReady(false); AttachmentCenter.debugRegister(fresh)
        if phase == "missing" {
            next.sendQueuedNow(try #require(next.queuedMessages.first?.id))
            try #require(await waitUntil { next.sendFailure != nil || !h.drafts.isEmpty })
            #expect(client.calls("prompt.submit").isEmpty && next.sendRetries.isEmpty)
        } else {
            #expect(fresh.items[file]?.localFile == a.localFile)
            #expect(fresh.stillOwns(a, profile: h.profile))
            if phase == "retry" {
                client.onCall { method, _ in
                    if method == "image.attach_bytes" { return ["attached": true, "path": "/sample/kite.jpg", "mime": "image/jpeg"] }
                    return ["status": "started", "admission_id": "kite"]
                }
                next.sendQueuedNow(try #require(next.queuedMessages.first?.id))
                try #require(await waitUntil { next.acceptedSends == 1 })
                #expect(client.calls("prompt.submit").map { $0.params["submission_id"]?.string } == ["hq-" + id])
                #expect(disk(next).isEmpty)
            }
        }
    }

    @Test(arguments: [false, true], ["reconnect", "reopen", "switch", "lostOwner", "signOut", "exhausted", "later"])
    func away(_ thread: Bool, _ mode: String) async throws {
        let root = BotsTest.tempDirectory(), h = try await open(root, thread: thread), s = h.session!, client = h.client
        defer { clean(s) }
        let saved = Mutex<[String]>([]), runtime = try #require(s.runtimeSessionId)
        if mode == "exhausted" || mode == "later" { s.retryTimes = [.milliseconds(160)] }
        client.onCall { method, params in
            if method == "session.activate" { return ["session_id": .string(runtime), "running": false] }
            guard method == "prompt.submit" else { return [:] }
            let word = params["text"]!.string!
            if client.calls(method).count == 1 || (word == "Blue" && (mode == "exhausted" || mode == "later")) { throw RPCError.notSent(.offline) }
            saved.withLock { $0.append(word) }
            return ["status": "started", "admission_id": .string(word)]
        }
        s.send("Blue")
        try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted })
        let id = try #require(h.lastUser?.id)
        if mode == "exhausted" { try #require(await waitUntil { !s.retryHeld }) }
        if mode == "later" || mode == "reconnect" { s.send("Green", mode: .queue) }
        if mode == "reopen" { client.setConnection(.reconnecting(attempt: 1)) }
        s.stopObserving()
        if thread && mode != "exhausted" { s.endThreadHold() }
        s.flushChanges()
        if mode == "exhausted" {
            #expect(h.drafts.isEmpty && saved.withLock { $0 }.isEmpty)
            #expect(disk(s).map(\.bubbleID) == [id])
            s.start()
            #expect(s.isQueueParked && s.queuedMessages.map(\.bubbleID) == [id])
            #expect(!s.messages.contains { $0.id == id })
            return
        }
        try #require(s.drainingAway && s.retryHeld)
        if mode == "switch" || mode == "lostOwner" || mode == "signOut" {
            s.deliveryOwner = { false }
            // A wake can see the owner leave before the model abandons its away chats.
            if mode == "lostOwner" { s.scheduleDeliveryChecks(wake: true) }
            s.abandonAwayDrain()
            if mode == "signOut" { QueueStash.shared.purge(accountId: s.account.id); QueueStash.shared.flush() }
            s.scheduleDeliveryChecks(wake: true)
            #expect(!s.drainingAway && s.sendRetries.isEmpty)
            #expect(disk(s).map(\.bubbleID) == (mode == "signOut" ? [] : [id]))
            #expect(h.drafts.isEmpty && client.calls("prompt.submit").count == 1)
            return
        }
        if mode == "later" {
            try #require(await waitUntil { saved.withLock { $0 } == ["Green"] })
            #expect(!s.isQueueParked && disk(s).map(\.bubbleID) == [id])
            return
        }
        if mode == "reopen" {
            s.start()
            #expect(s.messages.filter { $0.id == id && $0.delivery == .notSubmitted }.count == 1)
            #expect(s.queuedMessages.isEmpty)
        } else {
            client.setConnection(.reconnecting(attempt: 1))
        }
        client.setConnection(.ready); client.setReady(["session_authority": true, "heartbeat": true])
        try #require(await waitUntil { saved.withLock { $0 }.first == "Blue" })
        await h.emit([h.event("message.start", ["admission_id": "Blue"]), h.event("message.delta", ["text": "Done"]),
                      h.event("message.complete", ["admission_id": "Blue", "text": "Done"]), h.event("session.info", ["running": false])])
        if mode == "reconnect" { try #require(await waitUntil { saved.withLock { $0.count } == 2 }) }
        #expect(saved.withLock { $0 } == (mode == "reconnect" ? ["Blue", "Green"] : ["Blue"]))
        #expect(disk(s).isEmpty)
    }

    @Test func aThreadCreatedOffScreenKeepsItsOwnLiveClaim() async throws {
        let h = try ChatHarness(stored: "demo-parent", ready: ["session_authority": true, "heartbeat": true])
        let parent = h.make(), client = h.client, thread = "thread-" + UUID().uuidString
        let model = AppModel(testingThreadParent: parent, cacheDirectory: BotsTest.tempDirectory())
        let store = model.threadStore
        defer { store.reset(); model.botStore?.stop() }
        client.onCall { method, _ in
            if method == "session.create" || method == "session.activate" || method == "session.resume" {
                return ["session_id": .string(thread), "stored_session_id": .string(thread), "running": false, "messages": []]
            }
            guard method == "prompt.submit" else { return [:] }
            if client.calls(method).count == 1 { throw RPCError.notSent(.offline) }
            return ["status": "started", "admission_id": "kite"]
        }
        let bot = Bot(id: "default", name: "Otto", role: nil, preview: nil, lastActive: nil,
                      isWorking: false, unread: false, pinned: false, pinOrder: nil, sectionName: nil,
                      hidden: false, canonicalSessionId: "demo-parent", head: nil)
        let key = try #require(store.start(text: "Blue", in: parent, bot: bot, anchor: nil))
        let live = try #require(store.chatModel(for: key) as? LiveChatSession)
        live.lostSends = LostSends(base: BotsTest.tempDirectory())
        live.retryTimes = [.seconds(30)]
        defer { clean(live) }
        try #require(await waitUntil { live.retryHeld })
        let id = try #require(live.messages.last(where: { $0.role == .user })?.id)
        #expect(live.drainingAway && !live.observing && disk(live).map(\.bubbleID) == [id])
        #expect(store.removeFailed(key, in: parent) == nil)
        #expect(store.chatModel(for: key) as? LiveChatSession === live)
        live.endThreadHold()
        #expect(live.drainingAway)
        live.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { live.acceptedSends == 1 })
        #expect(client.calls("prompt.submit").map { $0.params["submission_id"]?.string } == ["hq-" + id, "hq-" + id])
        #expect(disk(live).isEmpty)
    }

    @Test(arguments: [false, true]) func anotherCopyCannotAdoptABusyDispatch(history: Bool) async throws {
        let root = BotsTest.tempDirectory(), id = "chat-" + UUID().uuidString
        let h = try ChatHarness(stored: id, ready: ["session_authority": true])
        h.setPage("24", rows: [])
        let a = h.make(), gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish(); a.stopObserving() }
        a.lostSends = LostSends(base: root)
        a.queueStash = QueueStash(base: root)
        a.deliveryLogin = { "fixture-login" }
        a.keepQueue()
        try #require(await h.open())
        a.runtimeSessionId = id
        a.applyServerQueue(from: ["pending": [], "queue_held": false])
        await h.emit([h.event("message.start", ["admission_id": "running"]), h.event("message.delta", ["text": "Thinking"])])
        h.client.onCall { method, params in
            if method == "session.resume" || method == "session.activate" {
                return ["session_id": .string(id), "stored_session_id": .string(id), "messages": [], "info": [:]]
            }
            guard method == "prompt.submit" else { return [:] }
            for await _ in gate.stream { break }
            if history { return ["status": "queued", "admission_id": "held", "input_id": params["submission_id"] ?? .null] }
            throw RPCError(code: 4001, message: "queue_full", data: ["reason": "queue_full"])
        }
        a.queuesNextSend = true
        a.send("Blue", mode: .queue)
        let item = try #require(a.queuedMessages.first)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        a.queueStash.flush()
        let account = a.account.id
        let before = try #require(LostSends(base: root).first(accountId: account, profile: a.profile, chatId: id))
        try #require(before.replay != nil && before.submission == "hq-" + item.bubbleID)
        let rows: [JSONValue] = [["role": "user", "content": "Blue", "row_id": 12, "input_id": .string(before.submission)]]
        if history { h.setPage("24", rows: rows); h.setPage("120", rows: rows) }
        let b = h.make()
        defer { b.stopObserving() }
        b.lostSends = a.lostSends
        b.queueStash = a.queueStash
        b.deliveryLogin = a.deliveryLogin
        b.keepQueue()
        try #require(await h.open())
        try #require(a.ownsStashedQueue && !b.ownsStashedQueue)
        b.restoreLostSends()
        #expect(b.deliveryWatches.isEmpty)
        #expect(!b.messages.contains { $0.delivery != nil })
        #expect(a.lostSends?.first(accountId: account, profile: a.profile, chatId: id) == before)
        if history {
            try #require(b.messages.contains { $0.rowId == 12 })
            a.lostSends?.flush()
        } else {
            gate.continuation.finish()
            try #require(await waitUntil { a.submittingQueueId == nil })
            try #require(a.removeQueued(item.id) == "Blue")
            #expect(QueueStash.load(accountId: account, base: root)[a.layoutScope] == nil)
            a.queueStash.flush()
            a.lostSends?.flush()
        }
        let other = try ChatHarness(stored: id, ready: ["session_authority": .bool(!history)])
        other.setPage("24", rows: history ? rows : [])
        other.setPage("120", rows: history ? rows : [])
        let cold = other.make()
        defer { cold.stopObserving() }
        cold.lostSends = LostSends(base: root)
        cold.queueStash = QueueStash(base: root)
        cold.deliveryLogin = a.deliveryLogin
        cold.deliveryTimes = [.milliseconds(10)]
        cold.keepQueue()
        #expect(cold.queuedMessages.isEmpty)
        try #require(await other.open())
        cold.runtimeSessionId = id
        cold.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(cold.lostSends?.count(accountId: account) == 0)
        #expect(other.client.calls("prompt.submit").isEmpty)
        other.client.onCall { _, _ in ["status": "started", "admission_id": "green", "user_row_id": 14] }
        cold.send("Green")
        try #require(await waitUntil { !other.client.calls("prompt.submit").isEmpty })
        #expect(other.client.calls("prompt.submit").map { $0.params["text"] } == ["Green"])
        gate.continuation.finish()
        #expect(await waitUntil { a.submittingQueueId == nil })
    }

}
