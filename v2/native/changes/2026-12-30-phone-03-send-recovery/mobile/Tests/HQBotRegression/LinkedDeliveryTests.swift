import Foundation
import Synchronization
import Testing
import UIKit
@testable import HermesHQNative

extension FakeGatewayClient: ExactPromptClient {
    func freezePrompt(_ params: JSONValue) -> JSONValue { params }
    func submitExact(_ params: JSONValue, timeout: Duration) async throws -> JSONValue {
        guard latestReady?["session_authority"]?.bool == true else { throw RPCError.notSent(.offline) }
        return try await call("prompt.submit", params, timeout: timeout)
    }
}

@Suite(.serialized) @MainActor struct LinkedDeliveryTests {
    enum Route: CaseIterable { case own, linked, child }
    @MainActor final class Pair {
        let app: AppModel
        let host: FakeGatewayClient
        let peer: FakeGatewayClient
        let links: LinkedBots
        let model: LinkedBotChat
        let row: LinkedBotRow
        let source: LinkedBots.Source
        let hostRecord: StoredAccount
        let peerRecord: StoredAccount
        let route: Route
        let id: String
        var chat: LiveChatSession!
        var firstCopy: LiveChatSession?
        final class Wire: Sendable {
            let attempts = Mutex(0)
            let submits = Mutex(0)
            let resumes = Mutex(0)
            let accepted = Mutex(0)
            let gone = Mutex(false)
            // One authenticated principal per source fixture, canonical target + request id.
            let admissions = Mutex<[String: JSONValue]>([:])
            nonisolated func submit(_ params: JSONValue, mode: String, attempt: Int) throws -> JSONValue {
                guard let target = params["session_id"]?.string, let request = params["submission_id"]?.string else {
                    throw RPCError(code: 4001, message: "invalid_params", data: nil)
                }
                if attempt == 1, mode == "replay-before" || mode == "replay-full" { throw RPCError.connectionLost("prompt.submit") }
                if attempt == 2, mode == "replay-full" {
                    throw RPCError(code: 4001, message: "queue_full", data: ["reason": "queue_full"])
                }
                let key = target + ":" + request
                try admissions.withLock { rows in
                    if let previous = rows[key], previous != params {
                        throw RPCError(code: 4001, message: "admission_conflict", data: [
                            "reason": "admission_conflict", "field": "request_id",
                            "detail": "this request id was already admitted with another payload"])
                    }
                    rows[key] = params
                }
                if attempt == 1 {
                    if mode == "replay-empty" { return [:] }
                    if mode == "replay-lost" { throw RPCError.timedOut("prompt.submit", after: .seconds(15)) }
                    throw RPCError.connectionLost("prompt.submit")
                }
                if mode == "replay-other" { throw RPCError(code: 4001, message: "admission_conflict", data: ["reason": "admission_conflict"]) }
                return ["status": "terminal", "outcome": "completed", "admission_id": .string("admit-" + request),
                        "ref": ["session_id": .string(target), "profile_id": "default"]]
            }
            let proof = Mutex<JSONValue?>(nil)
            let changed = Mutex(false)
            let failValidation = Mutex(false)
        }
        let wire = Wire()
        let gate = AsyncStream<Void>.makeStream()

        static func record(_ label: String) -> StoredAccount {
            let domain = UUID().uuidString.lowercased() + ".example.com"
            var record = StoredAccount(url: "https://" + domain, username: "demo",
                                       cookies: [SavedCookie(name: "session", value: "fixture", domain: domain, secure: true)], label: label)
            record.sessionIncarnation = UUID().uuidString
            return record
        }

        static func session(_ client: FakeGatewayClient, _ id: String) -> LiveChatSession {
            LiveChatSession(client: client, account: client.account, profile: "default", storedSessionId: id,
                            title: "Otto", head: nil, cache: .shared, resolveSessionId: nil, lastActive: nil)
        }

        init(_ route: Route, _ mode: String, authority: Bool = true, firstOwner: Bool = false) async throws {
            self.route = route
            let id = route == .child ? "same-child" : "same-id"
            self.id = id
            hostRecord = Self.record("Garden")
            peerRecord = Self.record("Studio")
            let ready: JSONValue = ["heartbeat": true, "session_authority": .bool(authority)]
            let home = try #require(hostRecord.gatewayAccount)
            let other = try #require(peerRecord.gatewayAccount)
            let a = FakeGatewayClient(account: home, ready: ready)
            let b = FakeGatewayClient(account: other, ready: ready)
            host = a
            peer = b
            app = AppModel(testingThreadParent: Self.session(a, id), cacheDirectory: BotsTest.tempDirectory())
            app.signIn.store.seedDemoAccounts([hostRecord, peerRecord])
            app.signIn.debugClientFactory = { $0.id == b.account.id ? b : a }
            app.settingsHub.model = app
            app.settingsHub.switcher.currentId = { a.account.id }
            links = LinkedBots(app)
            let source = try #require(links.sources.first { $0.id == b.account.id })
            let bot = Bot(id: "default", name: "Otto", role: "Painter", preview: nil, lastActive: nil,
                          isWorking: false, unread: false, pinned: false, pinOrder: nil, sectionName: nil,
                          hidden: false, canonicalSessionId: "same-id", head: nil)
            let row = LinkedBotRow(destination: a.account.id, key: .init(accountId: b.account.id, profile: "default"),
                                   openClaw: false, bot: bot)
            self.row = row
            self.source = source
            links.update(.init(profiles: ["default"]), source: source, owner: a.account.id)
            model = LinkedBotChat(links: links, source: source, row: row, readOnly: false)
            b.onCall { [wire, gate] method, params in
                switch method {
                case "profiles.list":
                    if wire.gone.withLock({ $0 }) { return ["profiles": []] }
                    if wire.failValidation.withLock({ $0 }) { throw RPCError.timedOut(method, after: .seconds(12)) }
                    let main = wire.changed.withLock { $0 } ? "moved" : "same-id"
                    if mode == "checking", wire.attempts.withLock({ $0 }) > 0 {
                        for await _ in gate.stream { break }
                    }
                    return ["profiles": [["name": "default", "display_name": "Otto", "canonical_session": ["id": .string(main)]]]]
                case "session.resume", "session.activate":
                    if mode.hasPrefix("reap"), wire.submits.withLock({ $0 }) > 0 {
                        let number = wire.resumes.withLock { $0 += 1; return $0 }
                        if mode == "reap-away" { throw RPCError.notSent(.offline) }
                        if number == 1, mode == "reap-hold" { for await _ in gate.stream { break } }
                        return ["session_id": "fresh", "session_key": .string(id), "stored_session_id": .string(id),
                                "profile": "default", "running": false, "messages": [], "info": [:]]
                    }
                    if mode == "resume", wire.failValidation.withLock({ $0 }) { throw RPCError.notSent(.offline) }
                    let sid = params["session_id"] ?? params["stored_session_id"] ?? .string(id)
                    return ["session_id": sid, "stored_session_id": sid, "profile": "default", "running": false, "messages": [], "info": [:]]
                case "image.attach_bytes":
                    let n = wire.attempts.withLock { $0 += 1; return $0 }
                    if mode == "upload" && n == 1 { throw RPCError.timedOut(method, after: .seconds(12)) }
                    if mode == "uploading" { for await _ in gate.stream { break } }
                    return ["attached": true, "path": "/sample/cache/images/blue.jpg", "mime": "image/jpeg", "count": 1]
                case "prompt.receipt":
                    if mode == "receipt" { for await _ in gate.stream { break } }
                    return ["status": "started", "admission_id": "admit",
                            "ref": ["session_id": .string(mode == "other" ? "elsewhere" : id), "profile_id": "default"]]
                case "image.attach": return ["attached": true, "path": params["path"] ?? .null, "count": 1]
                case "prompt.submit":
                    let submit = wire.submits.withLock { $0 += 1; return $0 }
                    if mode.hasPrefix("replay-") {
                        if mode == "replay-kill", submit == 1 { for await _ in gate.stream { break } }
                        return try wire.submit(params, mode: mode, attempt: submit)
                    }
                    if mode.hasPrefix("reap") {
                        if mode == "reap-missing" { throw RPCError(code: 4007, message: "session not found", data: nil) }
                        if mode == "reap-4007", submit == 1 { throw RPCError(code: 4007, message: "session no longer live", data: nil) }
                        if mode == "reap-twice" || submit == 1 { throw RPCError(code: 4001, message: "Session unavailable", data: nil) }
                        wire.accepted.withLock { $0 += 1 }
                    }
                    let n = wire.attempts.withLock { $0 += 1; return $0 }
                    if mode == "cutoff" || mode == "composer" { for await _ in gate.stream { break } }
                    if mode == "offline" || (["before", "checking"].contains(mode) && n == 1) { throw RPCError.notSent(.offline) }
                    if mode == "receipt" || mode == "other" { return ["admission_id": "admit"] }
                    if mode == "refused" { throw RPCError(code: 4007, message: "session not found", data: nil) }
                    if mode == "empty" { return [:] }
                    if mode == "after" || mode == "cutoff" { throw RPCError.connectionLost(method) }
                    return ["status": "started", "admission_id": params["text"] ?? "ok"]
                default: return [:]
                }
            }
            b.onRest { [wire] path, _ in
                if path.contains("profiles/sessions") {
                    if mode == "reap-hold", wire.changed.withLock({ $0 }) { return encodeJSON(["sessions": []]) }
                    return encodeJSON(["sessions": [["id": "same-child", "profile": "default", "title": "Blue",
                                                     "parent_session_id": "same-id", "source": "desktop"]]])
                }
                let rows: JSONValue = wire.proof.withLock { $0 } ?? []
                let sid = path.contains("same-child") ? "same-child" : "same-id"
                return encodeJSON(["session_id": .string(sid), "messages": rows, "total": .number(Double(rows.array?.count ?? 0))])
            }
            if mode == "composer", firstOwner {
                let other = Self.session(b, id)
                firstCopy = other
                other.lostSends = .shared
                other.keepQueue()
                other.start()
                try #require(await waitUntil { other.openSettled })
            }
            if route == .own {
                chat = Self.session(b, id)
                chat.deliveryLogin = { [peerRecord] in peerRecord.sessionIncarnation }
                chat.lostSends = .shared
                chat.keepQueue()
                chat.start()
            } else {
                await model.start()
                if route == .child {
                    await model.listSessions()
                    let child = try #require(model.sessions.first)
                    await model.choose(child)
                }
                let session = try #require(model.live, "\(model.error ?? "No linked session")")
                chat = session
            }
            try #require(await waitUntil { self.chat.openSettled })
            try #require(chat.storedSessionId == id)
            chat.deliveryTimes = [.milliseconds(90), .milliseconds(260)]
            chat.retryTimes = [.seconds(10)]
        }

        func send(_ word: String = "Blue") {
            if route == .own { chat.send(word, mode: .queue) }
            else { chat.linkedSend?(word, .queue) }
        }
        var calls: [FakeGatewayClient.Call] { peer.calls("prompt.submit") }
        var words: [String] { calls.compactMap { $0.params["text"]?.string } }
        var rows: [ChatMessage] { chat.messages.filter { $0.role == .user } }
        func replace() {
            var record = peerRecord
            record.sessionIncarnation = UUID().uuidString
            app.signIn.store.seedDemoAccounts([hostRecord, record])
        }
        func done() {
            gate.continuation.finish()
            model.stop()
            chat.stopObserving()
            chat.abandonAwayDrain()
            chat.releaseStashedQueue()
            #expect(host.calls.isEmpty && host.restLog.isEmpty)
            #expect(QueueStash.load(accountId: host.account.id).isEmpty)
            #expect(LostSends.shared.first(accountId: host.account.id, profile: "default", chatId: id) == nil)
            chat.queueStash.purge(accountId: peer.account.id)
            LostSends.shared.purge(accountId: peer.account.id)
            LinkedBotLinks.forget(peer.account)
        }
    }

    @Test(arguments: Route.allCases, ["before", "after", "empty", "offline"])
    func sameOutcome(_ route: Route, _ mode: String) async throws {
        let f = try await Pair(route, mode)
        defer { f.done() }
        f.chat.retryTimes = [.milliseconds(140)]
        f.send()
        if ["before", "offline"].contains(mode) {
            try #require(await waitUntil { f.rows.last?.delivery == .notSubmitted && f.chat.retryHeld })
            try #require(await waitUntil { !f.chat.retryHeld && f.calls.count == 2 })
            #expect(f.calls.first?.params["submission_id"] == f.calls.last?.params["submission_id"])
            #expect((f.rows.last?.delivery == .notSubmitted) == (mode == "offline"))
        } else {
            try #require(await waitUntil { f.rows.last?.delivery == .awaitingProof })
            let input = try #require(f.calls.first?.params["submission_id"])
            f.wire.proof.withLock { $0 = [["role": "user", "content": "Blue", "input_id": "old", "row_id": 4]] }
            try #require(await waitUntil { f.rows.last?.delivery == .unknown })
            #expect(!f.chat.deliveryHeld)
            f.wire.proof.withLock { $0 = [["role": "user", "content": "Blue", "input_id": input, "row_id": 5]] }
            f.chat.scheduleDeliveryChecks(wake: true)
            try #require(await waitUntil { f.rows.contains { $0.rowId == 5 && $0.delivery == nil } })
            #expect(f.words == ["Blue", "Blue", "Blue"])
            #expect(f.calls.allSatisfy { $0.params == f.calls.first?.params })
        }
        #expect(f.rows.count == 1)
        #expect(f.model.draft.isEmpty)
    }

    @Test(arguments: [Route.linked, .child], ["offline", "after", "cutoff", "exhausted"])
    func kill(_ route: Route, _ mode: String) async throws {
        let f = try await Pair(route, mode == "exhausted" ? "offline" : mode)
        defer { f.done() }
        if mode == "exhausted" { f.chat.retryTimes = [] }
        f.send()
        let parked = mode == "offline" || mode == "exhausted"
        try #require(await waitUntil { !f.calls.isEmpty && (mode == "cutoff" || f.rows.last?.delivery == (parked ? .notSubmitted : .awaitingProof)) })
        // Kill the original owner before reading the files. A reader without a sign-in binding stays read-only.
        f.model.stop()
        let next = Pair.session(f.peer, f.id)
        next.queueStash = QueueStash()
        next.lostSends = LostSends()
        next.keepQueue()
        next.start()
        defer { next.stopObserving(); next.releaseStashedQueue() }
        try #require(await waitUntil { next.openSettled })
        next.drainQueueHead()
        next.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(90))
        #expect(next.queueCardMessages.count + next.messages.filter { $0.role == .user }.count == 1)
        #expect(next.queueCardMessages.map(\.text) == (parked ? ["Blue"] : []))
        #expect(!parked || next.isQueueParked)
        #expect(next.sendRetries.isEmpty && f.words == ["Blue"])
    }

    @Test(arguments: [Route.linked, .child], ["before", "after", "cutoff"])
    func replacement(_ route: Route, _ mode: String) async throws {
        let f = try await Pair(route, mode)
        defer { f.done() }
        f.send()
        try #require(await waitUntil { !f.calls.isEmpty && (mode == "cutoff" || f.chat.deliveryHeld) })
        f.send("Green")
        let reads = f.peer.restLog.count
        f.replace()
        f.gate.continuation.finish()
        f.chat.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(420))
        #expect(f.words == ["Blue"])
        #expect(f.peer.restLog.count == reads)
        #expect(!f.chat.deliveryOwner())
    }

    @Test(arguments: [Route.linked, .child], ["checking", "receipt", "cutoff", "before"])
    func revokedWhileSuspended(_ route: Route, _ mode: String) async throws {
        let f = try await Pair(route, mode)
        defer { f.done() }
        f.send()
        try #require(await waitUntil { !f.calls.isEmpty && (mode == "cutoff" || f.chat.deliveryHeld) })
        if mode == "checking" {
            let reads = f.peer.calls("profiles.list").count
            f.chat.scheduleDeliveryChecks(wake: true)
            try #require(await waitUntil { f.peer.calls("profiles.list").count > reads })
        }
        if mode == "receipt" {
            try #require(await waitUntil { !f.peer.calls("prompt.receipt").isEmpty })
            #expect(f.peer.calls("prompt.receipt").first?.params["admission_id"] == "admit")
        }
        f.peer.setConnection(.signedOut(reason: "Fixture"))
        try #require(await waitUntil { f.model.live == nil })
        f.gate.continuation.finish()
        f.peer.setConnection(.ready)
        try await Task.sleep(for: .milliseconds(120))
        #expect(f.words == ["Blue"])
        if mode == "receipt" || mode == "cutoff" {
            #expect(LostSends.shared.first(accountId: f.peer.account.id, profile: "default", chatId: f.id) != nil)
        } else {
            #expect(QueueStash.load(accountId: f.peer.account.id)[f.chat.layoutScope]?.items.first?.text == "Blue")
        }
    }

    @Test(arguments: ["receipt", "other", "plain", "replaced"])
    func scopedEvidence(_ mode: String) async throws {
        let f = try await Pair(.linked, mode == "plain" ? "after" : mode == "replaced" ? "receipt" : mode, authority: mode != "plain")
        defer { f.done() }
        f.send()
        if mode != "plain" {
            try #require(await waitUntil { !f.peer.calls("prompt.receipt").isEmpty })
            if mode == "replaced" { f.replace() }
            f.gate.continuation.finish()
        }
        try await Task.sleep(for: .milliseconds(430))
        if mode == "receipt" { #expect(f.rows.count == 1 && f.rows.first?.delivery == nil) }
        else if mode == "replaced" { #expect(f.rows.first?.delivery != nil) }
        else { #expect(f.rows.first?.delivery == .unknown) }
        #expect(f.words == ["Blue"])
    }

    @Test(arguments: ["edit", "cancel", "moved", "reopen"]) func retained(_ mode: String) async throws {
        let f = try await Pair(.linked, "before")
        defer { f.done() }
        f.send()
        try #require(await waitUntil { f.rows.last?.delivery == .notSubmitted })
        let id = try #require(f.rows.first?.id)
        if mode == "reopen" {
            f.model.leave()
            await f.model.start()
            #expect(f.model.live === f.chat)
            f.model.sceneChanged(.active)
            try #require(await waitUntil { f.calls.count == 2 })
        } else if mode == "moved" {
            f.wire.changed.withLock { $0 = true }
            f.chat.scheduleDeliveryChecks(wake: true)
            try await Task.sleep(for: .milliseconds(180))
            #expect(!f.chat.retryHeld && f.words == ["Blue"])
        } else {
            f.model.draft = "Green"
            f.chat.retryAction(mode == "edit" ? .edit : .cancel, id: id)
            #expect(f.model.draft == (mode == "edit" ? "Blue\nGreen" : "Green"))
            #expect(f.rows.isEmpty)
        }
    }

    @Test(arguments: ["success", "changed", "replaced", "signedOut", "kill"]) func grant(_ mode: String) async throws {
        let suspended = ["kill", "replaced", "signedOut"].contains(mode)
        let f = try await Pair(.linked, suspended ? "uploading" : "upload")
        let center = f.chat.attachmentCenter, id = UUID().uuidString
        defer { f.done(); center.staging.remove(id) }
        _ = try center.staging.write(Data("abc".utf8), id: id, name: "blue.jpg")
        let file = DraftAttachment(id: id, kind: .image, name: "blue.jpg", localFile: "\(id)/blue.jpg", byteSize: 3,
                                   pixelWidth: 30, pixelHeight: 40, typeIdentifier: "public.jpeg", upload: .waiting)
        center.add(file, scope: f.chat.draftScope, profile: f.chat.profile)
        try #require(await waitUntil { f.model.attachments.count == 1 })
        f.send()
        try #require(await waitUntil { !f.peer.calls("image.attach_bytes").isEmpty })
        let item = try #require(QueueStash.load(accountId: f.peer.account.id)[f.chat.layoutScope]?.items.first)
        #expect(item.text == "Blue" && item.attachments.first?.id == id)
        if suspended {
            if mode == "kill" {
                let next = Pair.session(f.peer, f.id)
                next.queueStash = QueueStash()
                next.lostSends = LostSends()
                next.keepQueue()
                next.start()
                defer { next.stopObserving(); next.releaseStashedQueue() }
                try #require(await waitUntil { next.openSettled })
                #expect(next.isQueueParked && next.queuedMessages.first?.attachments.first?.id == id)
                #expect(next.messages.filter { $0.role == .user }.isEmpty)
                let url = try #require(center.staging.url(for: file))
                #expect(FileManager.default.fileExists(atPath: url.path))
                f.model.stop()
            } else if mode == "signedOut" { f.peer.setConnection(.signedOut(reason: "Fixture")) }
            else { f.replace() }
            f.gate.continuation.finish()
        } else {
            try #require(await waitUntil { f.rows.last?.delivery == .notSubmitted })
            if mode == "changed" { f.wire.changed.withLock { $0 = true } }
            f.chat.scheduleDeliveryChecks(wake: true)
        }
        try await Task.sleep(for: .milliseconds(260))
        let images = f.peer.calls("image.attach_bytes")
        #expect(images.count == (mode == "success" ? 2 : 1))
        #expect(images.first?.params["content_base64"] == images.last?.params["content_base64"])
        #expect(f.calls.count == (mode == "success" ? 1 : 0))
    }

    @Test(arguments: [Route.linked, .child]) func reconnectThroughNewPage(_ route: Route) async throws {
        let f = try await Pair(route, "before")
        defer { f.done() }
        f.send()
        try #require(await waitUntil { f.rows.last?.delivery == .notSubmitted })
        let id = try #require(f.rows.first?.id)
        f.model.leave()
        let opener = LinkedBotChat(links: f.links, source: f.source, row: f.row, readOnly: false)
        if route == .child { await opener.start(); await opener.listSessions() }
        let page = LinkedChatPage(model: opener, app: f.app)
        if route == .child {
            await opener.start()
            let child = try #require(opener.sessions.first)
            await opener.choose(child)
        } else { await opener.start() }
        let screen = try #require(page.children.compactMap { $0 as? ChatViewController }.first)
        #expect(screen.session === f.chat)
        #expect(f.rows.first?.id == id)
        f.model.sceneChanged(.active)
        try #require(await waitUntil { f.calls.count == 2 })
        #expect(f.calls.first?.params["submission_id"] == f.calls.last?.params["submission_id"])
    }

    @Test(arguments: ["source", "host"]) func ownershipAndPurge(_ owner: String) async throws {
        let f = try await Pair(.linked, "offline")
        defer { f.done() }
        f.send()
        try #require(await waitUntil { f.rows.last?.delivery == .notSubmitted })
        f.model.draft = "Green"
        f.model.stop()
        let account = owner == "host" ? f.host.account : f.peer.account
        LinkedBotLinks.forget(account)
        QueueStash.shared.purge(accountId: account.id)
        LostSends.shared.purge(accountId: account.id)
        let base = AppModel.listsCacheDirectory.appendingPathComponent("linked")
        let peerId = f.peer.account.id, hostId = f.host.account.id, scope = f.chat.layoutScope
        func drafts(_ id: String) -> [String] {
            DraftStore(accountId: id, base: base).load { _ in false }.values.map(\.text)
        }
        func parked() -> [String] { (QueueStash.load(accountId: peerId)[scope]?.items ?? []).map(\.text) }
        let green = owner == "host" ? ["Green"] : [], blue = owner == "host" ? ["Blue"] : []
        // Drafts and queues are written and removed on their own writers, so wait for the disk.
        _ = await waitUntil { drafts(hostId).isEmpty && drafts(peerId) == green && parked() == blue }
        // Past the 0.5 s draft debounce: a late write must not bring purged words back.
        try await Task.sleep(for: .milliseconds(700))
        #expect(drafts(hostId).isEmpty)
        #expect(drafts(peerId) == green)
        #expect(parked() == blue)
    }

    @Test(arguments: [Route.linked, .child], ["after", "offline"]) func reopenFromSource(_ route: Route, _ mode: String) async throws {
        let f = try await Pair(route, mode)
        defer { f.done() }
        f.send()
        try #require(await waitUntil { !f.calls.isEmpty && f.chat.deliveryHeld })
        let input = try #require(f.calls.first?.params["submission_id"])
        f.model.stop()
        let opener = LinkedBotChat(links: f.links, source: f.source, row: f.row, readOnly: false)
        defer { opener.stop() }
        await opener.start()
        if route == .child {
            await opener.listSessions()
            let item = try #require(opener.sessions.first)
            await opener.choose(item)
        }
        let next = try #require(opener.live)
        try #require(await waitUntil { next.openSettled })
        #expect(next.queueCardMessages.count + next.messages.filter { $0.role == .user }.count == 1)
        #expect(next.sendRetries.isEmpty && opener.draft.isEmpty)
        if mode == "after" {
            f.wire.proof.withLock { $0 = [["role": "user", "content": "Blue", "submission_ids": ["old", input], "row_id": 9]] }
            opener.sceneChanged(.active)
            try #require(await waitUntil { next.messages.contains { $0.rowId == 9 && $0.delivery == nil } })
        } else {
            opener.sceneChanged(.active)
            next.drainQueueHead()
            #expect(next.isQueueParked && next.queueCardMessages.map(\.text) == ["Blue"])
        }
        #expect(f.words == ["Blue"])
    }

    @Test(arguments: Route.allCases) func lateProofAfterFIFO(_ route: Route) async throws {
        let f = try await Pair(route, "after")
        defer { f.done() }
        f.send()
        try #require(await waitUntil { f.rows.last?.delivery == .awaitingProof && f.chat.deliveryHeld })
        let input = try #require(f.calls.first?.params["submission_id"])
        f.send("Green")
        f.send("Gold")
        #expect(f.words == ["Blue"])
        // Same name, same session and even the exact input on the host are not evidence here.
        f.host.emit(GatewayEvent(type: "message.complete", sessionId: f.id, seq: nil,
                                 payload: ["input_id": input, "role": "user", "row_id": 4, "text": "Blue"]))
        try #require(await waitUntil { f.calls.count == 9 && !f.chat.deliveryHeld })
        let sequence = ["Blue", "Green", "Gold"].flatMap { Array(repeating: $0, count: 3) }
        #expect(f.rows.count == 3 && f.rows.first?.delivery == .unknown)
        #expect(Set(f.calls.compactMap { $0.params["submission_id"]?.string }).count == 3)
        f.wire.proof.withLock { $0 = [["role": "user", "content": "Blue", "input_id": input, "row_id": 5]] }
        f.chat.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { f.rows.contains { $0.rowId == 5 && $0.delivery == nil } })
        #expect(f.rows.count == 3 && f.words == sequence)
    }

    @Test(arguments: [Route.linked, .child], ["success", "resume"]) func firstRuntimeAfterReclaim(_ route: Route, _ mode: String) async throws {
        let f = try await Pair(route, mode)
        defer { f.done() }
        f.chat.runtimeSessionId = nil
        if mode == "resume" { f.wire.failValidation.withLock { $0 = true } }
        f.send()
        if mode == "resume" {
            try #require(await waitUntil { f.rows.last?.delivery == .notSubmitted && f.chat.retryHeld })
            #expect(f.calls.isEmpty && f.chat.queuedMessages.isEmpty)
            f.wire.failValidation.withLock { $0 = false }
            f.model.sceneChanged(.active)
        }
        try #require(await waitUntil { f.words == ["Blue"] })
        #expect(f.chat.sendRetries.isEmpty && f.chat.queuedMessages.isEmpty)
    }

    @Test(arguments: Route.allCases, ["before", "lost", "after", "empty", "wake", "reconnect", "photo", "fifo", "conflict", "other"])
    func exactReplay(_ route: Route, _ mode: String) async throws {
        let f = try await Pair(route, "replay-" + mode)
        let center = f.chat.attachmentCenter, id = UUID().uuidString
        defer { f.done(); center.staging.remove(id) }
        if mode == "wake" { f.chat.deliveryTimes = [.seconds(10)] }
        if mode == "photo" {
            _ = try center.staging.write(Data("abc".utf8), id: id, name: "blue.jpg")
            let file = DraftAttachment(id: id, kind: .image, name: "blue.jpg", localFile: "\(id)/blue.jpg", byteSize: 3,
                                       pixelWidth: 30, pixelHeight: 40, typeIdentifier: "public.jpeg", upload: .waiting)
            center.add(file, scope: f.chat.draftScope, profile: f.chat.profile)
            if route != .own { try #require(await waitUntil { f.model.attachments.count == 1 }) }
        }
        if route == .own { f.chat.send("Blue", attachments: center.takeForSend(f.chat.draftScope).attachments) }
        else { f.send() }
        try #require(await waitUntil { !f.calls.isEmpty && f.chat.deliveryHeld })
        let original = try #require(f.calls.first?.params)
        if mode == "reconnect" {
            f.peer.setConnection(.reconnecting(attempt: 1))
            try #require(await waitUntil { f.chat.connection != .ready })
            try await Task.sleep(for: .milliseconds(320))
            #expect(f.calls.count == 1)
            f.peer.setConnection(.ready)
        } else if mode == "wake" {
            f.chat.scheduleDeliveryChecks(wake: true)
            f.chat.scheduleDeliveryChecks(wake: true)
        } else if mode == "fifo" {
            f.send("Green")
            f.send("Blue")
            #expect(f.calls.count == 1)
        } else if mode == "conflict" {
            // Even the same words in a different payload are not a receipt.
            f.wire.admissions.withLock { rows in for k in rows.keys { rows[k] = ["text": "Blue"] } }
        }
        try #require(await waitUntil { !f.chat.deliveryHeld && (mode != "fifo" || f.calls.count == 4) })
        let expected = mode == "fifo" ? 3 : 1
        #expect(f.wire.admissions.withLock { $0.count } == expected)
        #expect(f.rows.count == expected)
        #expect(f.rows.first?.delivery == (mode == "other" || mode == "conflict" ? .unknown : nil))
        try #require(f.calls.count >= 2)
        #expect(f.calls[1].params == original)
        if mode == "photo" { #expect(original["attachments"]?.array?.count == 1 && f.peer.calls("image.attach_bytes").count == 1) }
        if mode == "fifo" {
            #expect(f.words == ["Blue", "Blue", "Green", "Blue"])
            #expect(Set(f.calls.compactMap { $0.params["submission_id"]?.string }).count == 3)
        } else if mode != "other" { #expect(f.calls.count == 2) }
    }

    @Test(arguments: Route.allCases, ["kill", "restored", "stop", "session", "account", "expired", "dismiss", "login", "plain", "id-only"])
    func replayFences(_ route: Route, _ mode: String) async throws {
        let f = try await Pair(route, "replay-" + mode)
        defer { f.done() }
        f.chat.deliveryTimes = [.seconds(10)]
        f.send()
        try #require(await waitUntil { !f.calls.isEmpty && (mode == "kill" || f.chat.deliveryHeld) })
        let account = f.peer.account.id
        let original = try #require(f.calls.first?.params)
        if mode == "stop" { f.chat.stop() }
        if mode == "session" { f.chat.resolvedStoredId = "different" }
        if mode == "account" {
            if route == .own { f.chat.deliveryOwner = { false } } else { f.replace() }
        }
        if mode == "plain" { f.peer.setReady(["session_authority": false]) }
        if mode == "login" { f.chat.deliveryLogin = { "replacement" } }
        if mode == "id-only" || mode == "expired" {
            var entry = try #require(f.chat.lostSends?.first(accountId: account, profile: "default", chatId: f.id))
            if mode == "expired" { entry.at = Date().addingTimeInterval(-LiveChatSession.admissionRetention) }
            else { entry.replay = nil }
            f.chat.lostSends?.note(accountId: account, profile: "default", chatId: f.id, entry: entry)
        }
        if mode == "dismiss" {
            let id = try #require(f.rows.first?.id)
            f.chat.updateMessage(id) { $0.delivery = .unknown }
            f.chat.deleteUndelivered(id)
        }
        if mode == "kill" || mode == "restored" || mode == "stop" || mode == "dismiss" {
            let disk = LostSends()
            if mode != "dismiss" { #expect(disk.first(accountId: account, profile: "default", chatId: f.id) != nil) }
            f.chat.stopObserving()
            f.chat.releaseStashedQueue()
            f.chat.lostSends = nil
            let next = Pair.session(f.peer, f.id)
            next.queueStash = QueueStash()
            next.lostSends = disk
            next.deliveryLogin = { [record = f.peerRecord] in record.sessionIncarnation }
            next.keepQueue()
            next.deliveryTimes = [.milliseconds(90)]
            next.start()
            defer { next.stopObserving(); next.releaseStashedQueue() }
            try #require(await waitUntil { next.openSettled })
            next.scheduleDeliveryChecks(wake: true)
            try await Task.sleep(for: .milliseconds(260))
            if mode == "kill" || mode == "restored" {
                #expect(f.calls.count == 2 && f.calls.last?.params == original)
                #expect(next.messages.filter { $0.role == .user && $0.delivery == nil }.count == 1)
                #expect(disk.first(accountId: account, profile: "default", chatId: f.id) == nil)
            } else { #expect(f.calls.count == 1) }
        } else {
            f.chat.scheduleDeliveryChecks(wake: true)
            try await Task.sleep(for: .milliseconds(140))
            #expect(f.calls.count == 1)
        }
        #expect(f.wire.admissions.withLock { $0.count } == 1)
    }

    @Test(arguments: Route.allCases, ["4001", "4007", "twice", "missing", "away", "photo", "path"])
    func reapedRuntime(_ route: Route, _ mode: String) async throws {
        let f = try await Pair(route, "reap-" + mode, authority: mode != "path")
        let center = f.chat.attachmentCenter, id = UUID().uuidString
        defer { f.done(); center.staging.remove(id) }
        f.chat.queueDrainFallback = .seconds(10)
        var returned = ""
        if route == .own { f.chat.onDraftReturned = { words, _ in returned = words } }
        if mode == "photo" || mode == "path" {
            _ = try center.staging.write(Data("abc".utf8), id: id, name: "blue.jpg")
            let file = DraftAttachment(id: id, kind: .image, name: "blue.jpg", localFile: "\(id)/blue.jpg", byteSize: 3,
                                       pixelWidth: 30, pixelHeight: 40, typeIdentifier: "public.jpeg",
                                       upload: mode == "path" ? .uploaded(path: "/sample/blue.jpg", folder: "/sample") : .waiting)
            center.add(file, scope: f.chat.draftScope, profile: f.chat.profile)
            if route != .own { try #require(await waitUntil { f.model.attachments.count == 1 }) }
        }
        if route == .own { f.chat.send("Blue", attachments: center.takeForSend(f.chat.draftScope).attachments) }
        else { f.send() }
        try #require(await waitUntil { !f.calls.isEmpty && (f.rows.isEmpty || f.calls.count == 2 && f.rows.first?.delivery == nil) })
        let success = ["4001", "4007", "photo", "path"].contains(mode)
        #expect(f.wire.accepted.withLock { $0 } == (success ? 1 : 0))
        #expect(f.wire.resumes.withLock { $0 } == (mode == "missing" ? 0 : mode == "away" ? 2 : 1))
        #expect(f.rows.count == (success ? 1 : 0))
        #expect(f.chat.queuedMessages.map(\.text) == (mode == "away" ? ["Blue"] : []))
        #expect((route == .own ? returned : f.model.draft) == (mode == "missing" || mode == "twice" ? "Blue" : ""))
        #expect(f.chat.sendRetries.isEmpty)
        let sessions = success || mode == "twice" ? [f.id, "fresh"] : [f.id]
        #expect(f.calls.compactMap { $0.params["session_id"]?.string } == sessions)
        let input = try #require(f.calls.first?.params["submission_id"]?.string)
        #expect(f.calls.allSatisfy { $0.params["submission_id"]?.string == input })
        if mode == "photo" {
            #expect(f.peer.calls("image.attach_bytes").count == 1)
            let files = try #require(f.calls.first?.params["attachments"]?.array)
            #expect(files.count == 1 && f.calls.last?.params["attachments"]?.array == files)
        } else if mode == "path" {
            #expect(f.peer.calls("image.attach").compactMap { $0.params["session_id"]?.string } == [f.id, "fresh"])
        }
    }

    @Test(arguments: Route.allCases, ["account", "bot", "session", "stop", "kill"])
    func suspendedRecovery(_ route: Route, _ mode: String) async throws {
        let f = try await Pair(route, "reap-hold")
        defer { f.done() }
        var returned = ""
        if route == .own { f.chat.onDraftReturned = { words, _ in returned = words } }
        f.send()
        try #require(await waitUntil { f.wire.resumes.withLock { $0 } == 1 || !f.calls.isEmpty && f.rows.isEmpty })
        try #require(f.wire.resumes.withLock { $0 } == 1)
        #expect(f.chat.sendRetries.isEmpty)
        let account = f.peer.account.id
        let scope = f.chat.layoutScope
        if mode == "kill" {
            let next = Pair.session(f.peer, f.id)
            next.queueStash = QueueStash()
            next.lostSends = LostSends()
            next.keepQueue()
            next.start()
            defer { next.stopObserving(); next.releaseStashedQueue() }
            try #require(await waitUntil { next.openSettled })
            next.drainQueueHead()
            #expect(next.isQueueParked && next.queuedMessages.map(\.text) == ["Blue"])
            #expect(next.messages.allSatisfy { $0.role != .user })
            #expect(next.lostSends?.first(accountId: account, profile: "default", chatId: f.id) == nil)
            f.chat.stop()
        } else {
            if mode == "stop" { f.chat.stop() }
            // Own sessions take their owner decision from the app. Linked sessions exercise the real roster and login.
            else if route == .own { f.chat.deliveryOwner = { false } }
            else if mode == "account" { f.replace() }
            else if mode == "bot" { f.wire.gone.withLock { $0 = true } }
            else { f.wire.changed.withLock { $0 = true } }
            f.gate.continuation.finish()
            try #require(await waitUntil { f.chat.resumeStartedAt == nil && (f.rows.isEmpty || !f.chat.deliveryOwner() || f.calls.count > 1) })
            let parked = QueueStash.load(accountId: account)[scope]?.items.map(\.text) ?? []
            let draft = route == .own ? returned : f.model.draft
            #expect(parked + (draft.isEmpty ? [] : [draft]) == ["Blue"])
            if mode == "stop" { #expect(draft == "Blue") }
        }
        #expect(f.words == ["Blue"] && f.wire.accepted.withLock { $0 } == 0)
    }

    @Test(arguments: [Route.linked, .child]) func noReplacementAfterRefusal(_ route: Route) async throws {
        let f = try await Pair(route, "refused")
        defer { f.done() }
        f.send()
        try #require(await waitUntil { f.model.draft == "Blue" })
        f.model.sceneChanged(.active)
        #expect(f.rows.isEmpty && f.words == ["Blue"])
        #expect(f.chat.sendRetries.isEmpty && f.chat.queuedMessages.isEmpty)
    }

    @Test(arguments: [Route.linked, .child]) func preflightTimeout(_ route: Route) async throws {
        let f = try await Pair(route, "success")
        defer { f.done() }
        f.wire.failValidation.withLock { $0 = true }
        f.send()
        try #require(await waitUntil { f.rows.last?.delivery == .notSubmitted && f.chat.retryHeld })
        #expect(f.calls.isEmpty)
        let claim = try #require(f.rows.first?.id)
        #expect(QueueStash.load(accountId: f.peer.account.id)[f.chat.layoutScope]?.items.first?.bubbleID == claim)
        f.wire.failValidation.withLock { $0 = false }
        f.model.sceneChanged(.active)
        try #require(await waitUntil { f.calls.count == 1 })
        #expect(f.words == ["Blue"] && f.rows.count == 1)
    }

    @Test(arguments: Route.allCases) func exhaustedActionIsSingleUse(_ route: Route) async throws {
        let f = try await Pair(route, "before")
        defer { f.done() }
        f.chat.retryTimes = []
        f.send()
        try #require(await waitUntil { f.rows.last?.delivery == .notSubmitted && !f.chat.retryHeld })
        let id = try #require(f.rows.first?.id)
        f.chat.retryAction(.again, id: id)
        f.chat.retryAction(.again, id: id)
        f.chat.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { f.calls.count == 2 && f.rows.last?.delivery == nil })
        #expect(f.calls.first?.params["submission_id"] == f.calls.last?.params["submission_id"])
        #expect(f.rows.count == 1 && f.chat.sendRetries.isEmpty)
    }

    @Test(arguments: [Route.linked, .child]) func away(_ route: Route) async throws {
        let f = try await Pair(route, "before")
        defer { f.done() }
        f.send()
        try #require(await waitUntil { f.chat.retryHeld && f.words == ["Blue"] })
        f.send("Green")
        f.send("Gold")
        #expect(f.chat.queuedMessages.map(\.text) == ["Green", "Gold"])
        f.model.leave()
        #expect(f.model.live === f.chat)
        f.peer.setConnection(.offline(reason: "Fixture"))
        try #require(await waitUntil { f.chat.connection != .ready })
        f.peer.setConnection(.ready)
        for (i, word) in ["Blue", "Green"].enumerated() {
            try #require(await waitUntil { f.calls.count == i + 2 })
            try await Task.sleep(for: .milliseconds(60))
            for type in ["message.start", "message.complete", "session.info"] {
                f.peer.emit(GatewayEvent(type: type, sessionId: f.chat.runtimeSessionId ?? f.id, seq: nil,
                                         payload: ["admission_id": .string(word), "text": "Done", "running": false]))
            }
        }
        try #require(await waitUntil { f.calls.count == 4 })
        #expect(f.words == ["Blue", "Blue", "Green", "Gold"])
    }

    // Send through the editor, not LiveChatSession.send: a linked draft and its tray
    // have to pass the screen's handoff first. Hold the RPC to inspect the journal.
    @Test(arguments: [Route.own, .linked], ["idle", "busy", "idle-file", "busy-file", "rewind", "rewind-file"])
    func composerSendsWithoutReplacingAnotherScreensQueue(_ route: Route, _ mode: String) async throws {
        let rewind = mode.hasPrefix("rewind"), busy = mode.hasPrefix("busy"), photo = mode.hasSuffix("file")
        let f = try await Pair(route, "composer", firstOwner: !rewind)
        let owner = f.firstCopy ?? Pair.session(f.peer, f.id)
        let center = f.chat.attachmentCenter, id = UUID().uuidString
        let page = LinkedChatPage(model: f.model, app: f.app)
        defer {
            withExtendedLifetime(page) {}
            owner.stopObserving()
            owner.releaseStashedQueue()
            f.done()
            center.staging.remove(id)
        }
        if rewind {
            owner.lostSends = f.chat.lostSends
            owner.keepQueue()
            owner.start()
            try #require(await waitUntil { owner.openSettled })
        }
        f.chat.claimStashedQueue()
        try #require(owner.isLive && f.chat.isLive && owner.layoutScope == f.chat.layoutScope)
        try #require(f.chat.ownsStashedQueue == rewind && owner.ownsStashedQueue != rewind)
        let screen: ChatViewController
        if route == .own {
            screen = ChatViewController(session: f.chat)
            screen.loadViewIfNeeded()
        } else {
            page.loadViewIfNeeded()
            page.display(f.chat, bot: f.row.bot)
            screen = try #require(page.children.compactMap { $0 as? ChatViewController }.first)
        }
        if photo {
            _ = try center.staging.write(Data("abc".utf8), id: id, name: "blue.jpg")
            let file = DraftAttachment(id: id, kind: .image, name: "blue.jpg", localFile: "\(id)/blue.jpg", byteSize: 3,
                                       pixelWidth: 30, pixelHeight: 40, typeIdentifier: "public.jpeg", upload: .waiting)
            center.add(file, scope: f.chat.draftScope, profile: f.chat.profile)
            try #require(await waitUntil {
                screen.attachments?.hasAttachments == true && (route == .own || f.model.attachments.count == 1)
            })
        }
        screen.composer.text = "Blue"
        f.chat.turn.busy = busy
        f.chat.queuesNextSend = busy
        f.chat.authorityRewinding = rewind
        screen.composer.submit()
        if busy {
            #expect(f.calls.isEmpty)
            #expect(f.chat.queuedMessages.map(\.text) == ["Blue"])
            #expect(f.chat.queuedMessages.flatMap(\.attachments).map(\.id) == (photo ? [id] : []))
            f.chat.turn.busy = false
            f.chat.drainQueueHead()
        } else if rewind {
            try await Task.sleep(for: .milliseconds(100))
            #expect(f.calls.isEmpty && f.peer.calls("image.attach_bytes").isEmpty)
            f.chat.authorityRewinding = false
        }
        try #require(await waitUntil { !f.calls.isEmpty })
        let submission = try #require(f.calls.first?.params["submission_id"]?.string)
        let disk = LostSends().first(accountId: f.peer.account.id, profile: "default", chatId: f.id)
        #expect(disk?.submission == submission)
        #expect(screen.composer.text.isEmpty && center.draft(f.chat.draftScope).attachments.isEmpty)
        #expect(f.model.draft.isEmpty)
        f.gate.continuation.finish()
        try #require(await waitUntil { f.chat.sendRetries.isEmpty && f.chat.queuedMessages.isEmpty && !f.chat.turn.submitHeld })
        #expect(f.words == ["Blue"])
        #expect(f.peer.calls("image.attach_bytes").count == (photo ? 1 : 0))
        #expect(owner.ownsStashedQueue != rewind && owner.queuedMessages.isEmpty)
    }

    @Test(arguments: [Route.linked, .child]) func failedStagingLeavesTheEditorIntact(_ route: Route) async throws {
        let f = try await Pair(route, "checking"), root = BotsTest.tempDirectory()
        let center = f.chat.attachmentCenter, id = UUID().uuidString, account = f.peer.account.id
        defer { f.done(); center.staging.remove(id) }
        f.chat.releaseStashedQueue()
        f.chat.queueStash = QueueStash(base: root)
        f.chat.claimStashedQueue()
        try #require(f.chat.ownsStashedQueue)
        let dir = QueueStash.file(accountId: account, base: root).deletingLastPathComponent()
        try Data().write(to: dir)
        _ = try center.staging.write(Data("abc".utf8), id: id, name: "blue.jpg")
        let file = DraftAttachment(id: id, kind: .image, name: "blue.jpg", localFile: "\(id)/blue.jpg", byteSize: 3,
                                   pixelWidth: 30, pixelHeight: 40, typeIdentifier: "public.jpeg", upload: .waiting)
        center.add(file, scope: f.chat.draftScope, profile: f.chat.profile)
        let page = LinkedChatPage(model: f.model, app: f.app)
        defer { withExtendedLifetime(page) {} }
        page.loadViewIfNeeded()
        page.display(f.chat, bot: f.row.bot)
        let screen = try #require(page.children.compactMap { $0 as? ChatViewController }.first)
        screen.composer.text = "Blue"
        let path = AppModel.listsCacheDirectory.appendingPathComponent("linked")
        func words() -> [String] { DraftStore(accountId: account, base: path).load { _ in false }.values.map(\.text) }
        center.flush()
        try #require(await waitUntil(timeout: .seconds(3)) { words() == ["Blue"] && f.model.attachments.count == 1 })
        f.wire.attempts.withLock { $0 = 1 } // Hold validation, before upload or submit.
        let reads = f.peer.calls("profiles.list").count
        let toast = try #require(screen.view.subviews.compactMap { $0 as? ChatNoticeToast }.first)
        try #require(!toast.isShowing)
        let changed = screen.composer.onTextChange
        var edits: [String] = []
        screen.composer.onTextChange = { edits.append($0); changed?($0) }
        screen.composer.submit()
        #expect(!edits.contains(""))
        try await Task.sleep(for: .milliseconds(450))
        #expect(screen.composer.text == "Blue" && screen.attachments?.hasAttachments == true)
        #expect(toast.isShowing)
        #expect(f.model.draft == "Blue")
        #expect(f.model.attachments.map(\.id) == [id])
        #expect(words() == ["Blue"])
        #expect(DraftStore(accountId: account).load { _ in true }[f.chat.draftScope]?.attachments.map(\.id) == [id])
        #expect(QueueStash.load(accountId: account, base: root).isEmpty)
        #expect(LostSends().count(accountId: account) == 0)
        #expect(f.peer.calls("profiles.list").count == reads)
        #expect(f.chat.sendRetries.isEmpty && f.chat.queuedMessages.isEmpty && f.rows.isEmpty)
        f.gate.continuation.finish()
        try await Task.sleep(for: .milliseconds(100))
        #expect(f.calls.isEmpty && f.peer.calls("image.attach_bytes").isEmpty)
    }

    @Test func aDefiniteRefusalOnReplayEndsPermissionBeforeTheNextWake() async throws {
        let f = try await Pair(.linked, "replay-full")
        defer { f.done() }
        f.chat.deliveryTimes = [.milliseconds(90), .seconds(10)]
        f.send()
        try #require(await waitUntil { f.calls.count == 2 && !f.chat.deliveryReading })
        let disk = LostSends().first(accountId: f.peer.account.id, profile: "default", chatId: f.id)
        #expect(disk?.replay == nil && disk?.refused == true)
        f.chat.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(350))
        #expect(f.calls.count == 2 && !f.chat.deliveryHeld)
        #expect(f.wire.admissions.withLock { $0.isEmpty })
        #expect(f.rows.first?.delivery == .refused)
    }

    @Test func aDifferentPayloadConflictIsNotAReceipt() async throws {
        let f = try await Pair(.linked, "replay-conflict")
        defer { f.done() }
        f.send()
        try #require(await waitUntil { !f.calls.isEmpty && f.chat.deliveryHeld })
        f.wire.admissions.withLock { rows in for k in rows.keys { rows[k] = ["text": "Green"] } }
        try #require(await waitUntil { !f.chat.deliveryHeld && f.calls.count >= 2 })
        #expect(f.rows.first?.delivery == .unknown)
        #expect(LostSends().count(accountId: f.peer.account.id) == 1)
    }

}
