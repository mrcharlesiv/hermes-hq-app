import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

/// The app's side of a share that outlived its sheet: no silent end, every connected gateway, in order.
@Suite(.serialized) @MainActor struct ShareSettleTests {
    final class Wire: Sendable {
        let rows = Mutex<[String]>([])          // admissions, one per submission id
        let attempts = Mutex<[String]>([])
        nonisolated func submit(_ params: JSONValue) -> JSONValue {
            let input = params["submission_id"]?.string ?? ""
            attempts.withLock { $0.append(params["text"]?.string ?? "") }
            rows.withLock { if !$0.contains(input) { $0.append(input) } }
            return ["status": "started", "admission_id": .string("admit-" + input), "input_id": .string(input),
                    "ref": ["session_id": params["session_id"] ?? .null, "profile_id": "ivy"]]
        }
    }

    final class Flag: Sendable {
        let on = Mutex(true)
        let count = Mutex(0)
    }

    final class Box {
        let folder = ShareTemp.folder("share-settle")
        lazy var store = ShareStore(folder: folder)
        lazy var lost = LostSends(base: folder.appending(path: "journal"))
        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    static let login = "login-one"

    static func record(_ account: String, chat: String = "chat-main", text: String = "Blue", main: Bool = true,
                       login: String = login, at: Date = Date(), photo: Bool = false) throws -> ShareDelivery {
        var params: [String: Any] = ["session_id": chat, "submission_id": "hq-share-" + UUID().uuidString.lowercased(),
                                     "profile": "ivy", "text": text, "queued": true]
        if photo { params["attachments"] = [["path": "/sample/sky.jpg", "mime": "image/jpeg"]] }
        return ShareDelivery(account: account, login: login, profile: "ivy", target: chat, main: main, at: at,
                             params: try JSONSerialization.data(withJSONObject: params))
    }

    static func input(_ record: ShareDelivery) -> String {
        (try? JSONDecoder().decode(JSONValue.self, from: record.params))?["submission_id"]?.string ?? ""
    }

    /// The gateway. `submit`: what `prompt.submit` does instead of admitting.
    static func script(_ client: FakeGatewayClient, wire: Wire, main: String = "chat-main", history: [String] = [],
                       roster: RPCError? = nil, resume: RPCError? = nil, resumed: String? = nil,
                       submit: (@Sendable (JSONValue) throws -> JSONValue?)? = nil) {
        client.onCall { method, params in
            switch method {
            case "profiles.list":
                if let roster { throw roster }
                return ["profiles": [["name": "ivy", "display_name": "Ivy", "canonical_session": ["id": .string(main)]]]]
            case "session.resume":
                if let resume { throw resume }
                return ["session_id": resumed.map(JSONValue.string) ?? params["session_id"] ?? .null]
            case "prompt.submit":
                if let answer = try submit?(params) { return answer }
                return wire.submit(params)
            default: return [:]
            }
        }
        client.onRest { path, _ in
            if path.contains("profiles/sessions") { return encodeJSON(["sessions": []]) }
            let rows = history.enumerated().map { index, input -> JSONValue in
                ["row_id": .number(Double(index + 1)), "role": "user", "content": "Blue", "input_id": .string(input)]
            }
            let chat = path.contains("chat-new") ? "chat-new" : path.contains("side") ? "side" : "chat-main"
            return encodeJSON(["session_id": .string(chat), "messages": .array(rows)])
        }
    }

    nonisolated static func refusal(_ code: Int, _ reason: String) -> RPCError {
        RPCError(code: code, message: reason, data: ["reason": .string(reason)])
    }

    private func client(authority: Bool = true) -> FakeGatewayClient {
        FakeGatewayClient(ready: ["session_authority": .bool(authority)])
    }

    private func drain(_ box: Box, _ client: FakeGatewayClient, login: String = login) async {
        await ShareRecovery.drain(store: box.store, client: client, login: login, lost: box.lost, isCurrent: { true })
    }

    private func save(_ box: Box, _ record: ShareDelivery) throws { try box.store.begin(record).release() }

    private func entries(_ box: Box, _ account: String) -> [(chat: String, entry: LostSends.Entry)] {
        box.lost.flush()
        return LostSends.load(accountId: account, base: box.folder.appending(path: "journal"))
            .flatMap { key, list in list.map { (String(key.split(separator: "\u{1F}").last ?? ""), $0) } }
    }

    @Test func refusedPhotoNeverOffersCaptionOnlyRetry() async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id
        let record = try Self.record(account, photo: true)
        try save(box, record)
        Self.script(client, wire: wire) { _ in throw Self.refusal(4001, "queue_full") }
        await drain(box, client)
        let chat = LiveChatSession(client: client, account: client.account, profile: "ivy", storedSessionId: record.target,
                                   title: "Ivy", head: nil, cache: makeTempCache(), resolveSessionId: nil, lastActive: nil)
        chat.lostSends = LostSends(base: box.folder.appending(path: "journal"))
        chat.restoreLostSends()
        let bubble = try #require(chat.messages.first { $0.role == .user })
        #expect(bubble.delivery == .refused)
        let row = try #require(ChatRowBuilder.build(.init(messages: [bubble], isRunning: false, botName: "Ivy", expanded: [])).last)
        guard case .sendState(let state) = row.kind else { Issue.record("Missing delivery line"); return }
        #expect(state.text.hasPrefix(hqText("Not sent")) && state.dismissesDelivery && state.retryActions.isEmpty)
        chat.sendAgain(bubble.id)
        #expect(chat.sendAgainChecking.isEmpty)
        #expect(client.calls("prompt.submit").count == 1)
        chat.deleteUndelivered(bubble.id)
        #expect(chat.lostSends?.count(accountId: account) == 0)
    }

    @Test func expiryWhileResumingPreventsReplay() async throws {
        let box = Box(), wire = Wire(), client = client()
        let limit = LiveChatSession.admissionRetention - LostSends.clockSkewTolerance
        let record = try Self.record(client.account.id, at: Date().addingTimeInterval(1 - limit))
        try save(box, record)
        Self.script(client, wire: wire)
        client.onCall { method, params in
            if method == "profiles.list" { return ["profiles": [["name": "ivy", "display_name": "Ivy", "canonical_session": ["id": "chat-main"]]]] }
            if method == "session.resume" {
                try await Task.sleep(for: .milliseconds(1100))
                return ["session_id": "chat-main"]
            }
            return [:]
        }
        await drain(box, client)
        #expect(client.calls("session.resume").count == 1)
        #expect(client.calls("prompt.submit").isEmpty)
    }

    @Test func pendingShareCountsOnceDuringHandoff() throws {
        let box = Box(), account = UUID().uuidString, record = try Self.record(account)
        try save(box, record)
        #expect(SignOutWords.pending(accountId: account, shares: box.store, lost: box.lost).unsent == 1)
        box.lost.note(accountId: account, profile: record.profile, chatId: record.target,
                      entry: .init(id: "rekeyed", text: "Blue", at: record.at, inputId: Self.input(record)))
        #expect(SignOutWords.pending(accountId: account, shares: box.store, lost: box.lost).unsent == 1)
        #expect(SignOutWords.pending(accountId: UUID().uuidString, shares: box.store, lost: box.lost).unsent == 0)
    }

    nonisolated static let givenUp = ["refused", "full", "attachment", "moved", "gone", "resume", "rotated", "expired", "login"]

    @Test(arguments: givenUp) func everyGiveUpShowsOneRow(_ mode: String) async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id
        let side = mode == "gone"
        let record = try Self.record(account, chat: side ? "side" : "chat-main", main: !side,
                                     login: mode == "login" ? "login-before" : Self.login,
                                     at: mode == "expired" ? Date().addingTimeInterval(-8 * 86_400) : Date(),
                                     photo: mode == "attachment")
        try save(box, record)
        Self.script(client, wire: wire, main: mode == "moved" ? "chat-new" : "chat-main",
                    resume: mode == "resume" ? RPCError(code: 4007, message: "session not found", data: nil) : nil,
                    resumed: mode == "rotated" ? "chat-new" : nil) { _ in
            switch mode {
            case "refused": throw RPCError(code: 4001, message: "Session unavailable", data: nil)
            case "full": throw Self.refusal(4001, "queue_full")
            case "attachment": throw Self.refusal(4001, "invalid_params")
            default: return nil
            }
        }
        await drain(box, client)
        await drain(box, client)
        let rows = entries(box, account)
        #expect(rows.count == 1 && box.store.deliveryFiles(account: account).isEmpty)
        let row = try #require(rows.first)
        #expect(row.entry.text == "Blue" && row.entry.submission == Self.input(record))
        // "Not delivered" only when the gateway certainly never took it.
        let known = mode == "full" || mode == "attachment"
        #expect(row.entry.notDeliveredText == (known ? "Blue" : nil))
        #expect(row.chat == (mode == "moved" || mode == "rotated" ? "chat-new" : "chat-main"))
        #expect(wire.rows.withLock { $0 }.isEmpty)
        #expect(client.calls("prompt.submit").count == (["refused", "full", "attachment"].contains(mode) ? 1 : 0))

        // The row the chat draws from that entry.
        let chat = LiveChatSession(client: client, account: client.account, profile: "ivy", storedSessionId: row.chat,
                                   title: "Ivy", head: nil, cache: .shared, resolveSessionId: nil, lastActive: nil)
        chat.lostSends = box.lost
        chat.restoreLostSends()
        chat.restoreLostSends()
        let bubbles = chat.messages.filter { $0.role == .user }
        #expect(bubbles.count == 1 && bubbles.first?.plainText == "Blue")
        #expect(bubbles.first?.delivery == (mode == "attachment" ? .refused : known ? nil : .unknown))
        #expect(bubbles.first?.error == LiveChatSession.unconfirmedMark)
        if mode == "moved" {
            let copy = ChatMessage(id: "stored-row-30-user", role: .user, parts: [.text("Blue")], timestamp: Date(), rowId: 30)
            chat.insertMessage(copy, at: 0)
            chat.deleteUndelivered(try #require(bubbles.first).id)
            let rows = ChatRowBuilder.build(.init(messages: chat.messages, isRunning: false, botName: "Ivy", expanded: []))
            #expect(chat.messages.map(\.id) == [copy.id])
            #expect(rows.count == ChatRowBuilder.build(.init(messages: [copy], isRunning: false, botName: "Ivy", expanded: [])).count)
            #expect(client.calls("prompt.submit").isEmpty)
        }
    }

    @Test(arguments: ["delivered", "login-delivered"]) func proofLeavesNoRow(_ mode: String) async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id
        let record = try Self.record(account, login: mode == "delivered" ? Self.login : "login-before")
        try save(box, record)
        Self.script(client, wire: wire, history: [Self.input(record)])
        await drain(box, client)
        #expect(entries(box, account).isEmpty && box.store.deliveryFiles(account: account).isEmpty)
        #expect(client.calls("prompt.submit").isEmpty)
    }

    @Test(arguments: ["offline", "roster", "timeout", "server", "resume", "downgrade"])
    func notSettledStays(_ mode: String) async throws {
        let box = Box(), wire = Wire(), client = client(authority: mode != "downgrade"), account = client.account.id
        try save(box, try Self.record(account))
        Self.script(client, wire: wire, roster: mode == "roster" ? RPCError.timedOut("profiles.list", after: .seconds(1)) : nil,
                    resume: mode == "resume" ? RPCError.connectionLost("session.resume") : nil) { _ in
            if mode == "timeout" { throw RPCError.timedOut("prompt.submit", after: .seconds(1)) }
            if mode == "server" { throw RPCError(code: 5000, message: "disk", data: nil) }
            return nil
        }
        if mode == "offline" { client.report(.offline(reason: "away")) }
        await drain(box, client)
        #expect(entries(box, account).isEmpty && box.store.deliveryFiles(account: account).count == 1)
    }

    /// Killed after the row was written and before the record went: the next run keeps one row.
    @Test(arguments: ["login", "rekeyed", "same-login"]) func rowFirstThenRemoval(_ mode: String) async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id
        let record = try Self.record(account, login: mode == "same-login" ? Self.login : "login-before")
        Self.script(client, wire: wire)
        box.lost.note(accountId: account, profile: "ivy", chatId: "chat-main",
                      entry: .init(id: mode == "rekeyed" ? "local-user-lost-1" : Self.input(record), text: "Blue",
                                   at: record.at, inputId: Self.input(record), ordinary: true))
        try save(box, record)
        await drain(box, client)
        #expect(entries(box, account).count == 1 && box.store.deliveryFiles(account: account).isEmpty)
        #expect(client.calls("prompt.submit").isEmpty)
    }

    @Test func signOutLeavesNeitherRowNorRecord() async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id, store = box.store
        try save(box, try Self.record(account))
        Self.script(client, wire: wire) { _ in
            store.purgeDeliveries(account: account)
            throw RPCError(code: 4001, message: "Session unavailable", data: nil)
        }
        await drain(box, client)
        #expect(entries(box, account).isEmpty && box.store.deliveryFiles(account: account).isEmpty)
    }

    @Test func oneChatGoesInTheOrderMade() async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id
        let texts = (1...6).map { "number \($0)" }
        for (index, text) in texts.enumerated() {
            try save(box, try Self.record(account, text: text, at: Date().addingTimeInterval(Double(index) - 60)))
        }
        try save(box, try Self.record(account, chat: "side", text: "elsewhere", main: false, login: "login-before"))
        let down = Flag()
        Self.script(client, wire: wire) { params in
            if params["text"]?.string == "number 1", down.on.withLock({ $0 }) { throw RPCError.connectionLost("prompt.submit") }
            return nil
        }
        await drain(box, client)
        // The first is still being tried: nobody overtakes it. The other chat's is settled.
        #expect(wire.attempts.withLock { $0 }.isEmpty && box.store.deliveryFiles(account: account).count == 6)
        #expect(entries(box, account).count == 1)
        down.on.withLock { $0 = false }
        await drain(box, client)
        #expect(wire.attempts.withLock { $0 } == texts && wire.rows.withLock { $0.count } == 6)
    }

    @Test func aGivenUpOneDoesNotBlock() async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id
        try save(box, try Self.record(account, text: "old", at: Date().addingTimeInterval(-8 * 86_400)))
        try save(box, try Self.record(account, text: "new"))
        Self.script(client, wire: wire)
        await drain(box, client)
        #expect(wire.attempts.withLock { $0 } == ["new"] && box.store.deliveryFiles(account: account).isEmpty)
        #expect(entries(box, account).map(\.entry.text) == ["old"])
    }

    @Test func anExtensionStillHoldingTheFirstBlocksTheSecond() async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id
        let owner = try box.store.begin(try Self.record(account, text: "first", at: Date().addingTimeInterval(-5)))
        try save(box, try Self.record(account, text: "second"))
        Self.script(client, wire: wire)
        await drain(box, client)
        #expect(wire.attempts.withLock { $0 }.isEmpty)
        owner.release()
        await drain(box, client)
        #expect(wire.attempts.withLock { $0 } == ["first", "second"])
    }

    @Test func moreThanTwentyGivenUpSharesKeepEveryRow() async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id
        let records = try (0..<25).map { try Self.record(account, text: "share \($0)", login: "login-before") }
        for record in records { try save(box, record) }
        Self.script(client, wire: wire)
        await drain(box, client)
        #expect(box.store.deliveryFiles(account: account).isEmpty)
        #expect(Set(entries(box, account).map(\.entry.submission)) == Set(records.map(Self.input)))
        #expect(wire.rows.withLock { $0 }.isEmpty)
    }

    @Test func aRowBeforeAKillSurvivesAnotherChatMove() async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id
        let record = try Self.record(account)
        box.lost.note(accountId: account, profile: "ivy", chatId: "chat-new",
                      entry: .init(id: Self.input(record), text: "Blue", at: record.at, inputId: Self.input(record), ordinary: true, gaveUp: true))
        box.lost.flush(accountId: account)
        try save(box, record)
        Self.script(client, wire: wire, main: "chat-newer")
        await drain(box, client)
        #expect(entries(box, account).count == 1 && box.store.deliveryFiles(account: account).isEmpty)
        #expect(client.calls("prompt.submit").isEmpty)
    }

    // MARK: Every connected gateway

    @Test(arguments: ["all", "off", "away", "sleeping", "locked-home"])
    func theGatewayNotInUse(_ mode: String) async throws {
        let home = LinkedDeliveryTests.Pair.record("Garden")
        var peer = LinkedDeliveryTests.Pair.record("Studio")
        if mode == "sleeping" { peer.url = "https://sleepy-\(UUID().uuidString.lowercased()).example.com" }
        let a = FakeGatewayClient(account: home.gatewayAccount!, ready: ["session_authority": true])
        let b = FakeGatewayClient(account: peer.gatewayAccount!, ready: ["session_authority": true])
        let app = AppModel(testingThreadParent: LinkedDeliveryTests.Pair.session(a, "chat-main"), cacheDirectory: BotsTest.tempDirectory())
        app.signIn.store.seedDemoAccounts([home, peer])
        let dialed = Flag()
        app.gatewayPool.makeClient = { _ in dialed.count.withLock { $0 += 1 }; return b }
        app.gatewayPool.isCloudURL = { $0.host?.hasPrefix("sleepy-") == true }
        app.gatewayPool.isSleepingCloud = { $0.host?.hasPrefix("sleepy-") == true }
        let account = b.account.id, store = ShareRecovery.store, wire = Wire(), homeWire = Wire()
        if mode == "locked-home" { GatewayLock.set(true, key: a.account.policyKey) }
        defer {
            GatewayLock.set(false, key: a.account.policyKey)
            app.gatewayPool.tearDownAll()
            store.purgeDeliveries(account: account)
            store.purgeDeliveries(account: a.account.id)
            LostSends.shared.purge(accountId: account)
        }
        Self.script(a, wire: homeWire)
        Self.script(b, wire: wire)
        if mode == "away" {
            b.report(.offline(reason: "away"))
            try store.begin(try Self.record(a.account.id, login: try #require(home.sessionIncarnation))).release()
        }
        try store.begin(try Self.record(account, login: try #require(peer.sessionIncarnation))).release()
        app.gatewayPool.reconcile(primaryId: a.account.id, enabled: mode != "off")
        app.recoverShares()
        if mode == "all" || mode == "locked-home" {
            #expect(await waitUntil { store.deliveryFiles(account: account).isEmpty })
            #expect(wire.rows.withLock { $0.count } == 1 && app.account?.id == a.account.id)
            #expect(a.calls("prompt.submit").isEmpty && dialed.count.withLock { $0 } == 1)
            return
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(wire.attempts.withLock { $0 }.isEmpty && store.deliveryFiles(account: account).count == 1)
        #expect(dialed.count.withLock { $0 } == (mode == "away" ? 1 : 0))
        guard mode == "away" else { return }
        #expect(await waitUntil { store.deliveryFiles(account: a.account.id).isEmpty })
        #expect(homeWire.rows.withLock { $0.count } == 1) // the away gateway did not hold this one back
        b.report(.ready)     // no activation, no switch: coming back is enough
        #expect(await waitUntil { store.deliveryFiles(account: account).isEmpty })
        #expect(wire.rows.withLock { $0.count } == 1)
    }

    // MARK: The two earlier gaps

    @Test func aPlainGatewayRefusalStaysARefusal() {
        for (code, reason) in [(5000, nil), (-32603, nil), (4001, "admission_conflict")] as [(Int, String?)] {
            #expect(!ShareSocket.unprovable(shareSubmit: true, authority: false, code: code, reason: reason))
            #expect(ShareSocket.unprovable(shareSubmit: true, authority: true, code: code, reason: reason))
            #expect(!ShareSocket.unprovable(shareSubmit: false, authority: true, code: code, reason: reason))
        }
    }

    @Test func suspensionExpiryLetsTheLockGo() throws {
        let box = Box()
        try save(box, try Self.record("a"))
        let file = try #require(box.store.deliveryFiles(account: "a").first)
        let expire = Mutex<(@Sendable (Bool) -> Void)?>(nil)
        guard let owner = ShareLease(taking: file, hold: { work in expire.withLock { $0 = work } }) else { Issue.record("not taken"); return }
        #expect(ShareLease(taking: file) == nil)
        let handler = expire.withLock { $0 }
        guard let run = handler else { Issue.record("no activity"); return }
        run(true)
        #expect(!owner.current && ShareLease(taking: file) != nil)
    }

    @Test(arguments: [false, true]) func anotherDevicesSteerCannotSettleARefusal(photo: Bool) async throws {
        let box = Box(), wire = Wire(), client = client(), account = client.account.id
        let record = try Self.record(account, photo: photo)
        try save(box, record)
        Self.script(client, wire: wire) { _ in throw Self.refusal(4001, "queue_full") }
        await drain(box, client)
        let chat = LiveChatSession(client: client, account: client.account, profile: "ivy", storedSessionId: record.target,
                                   title: "Ivy", head: nil, cache: makeTempCache(), resolveSessionId: nil, lastActive: nil)
        chat.lostSends = LostSends(base: box.folder.appending(path: "journal"))
        let steer: JSONValue = ["role": "user", "display_kind": "steer", "row_id": 16,
            "timestamp": .number(record.at.timeIntervalSince1970 - 30),
            "content": "[OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once at this position; not tool output and not a new delivery when replayed from conversation history]\nBlue\n[/OUT-OF-BAND USER MESSAGE]"]
        let other = try #require(Hydration.fold([steer]).messages.first)
        try #require(other.storedSteer && other.plainText == "Blue")
        chat.insertMessage(other, at: 0)
        chat.restoreLostSends()
        chat.settleLostSends()
        #expect(chat.messages.count == 2)
        #expect(chat.lostSends?.count(accountId: account) == 1)
        let local = try #require(chat.messages.first { $0.error != nil })
        if photo { chat.sendAgain(local.id); #expect(chat.sendAgainChecking.isEmpty) }
        chat.deleteUndelivered(local.id)
        #expect(chat.messages.map(\.id) == [other.id])
        #expect(client.calls("prompt.submit").count == 1)
    }

}
