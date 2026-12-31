import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct ShareHandoffTests {
    typealias Ledger = ShareDeliveryTests.Ledger

    @Test(arguments: ["kill-before", "kill-after", "kill-before-admission", "answered", "login", "session", "removed", "plain", "read", "busy", "expired"])
    func exclusiveHandoff(_ mode: String) async throws {
        let folder = ShareTemp.folder("share-owner"), store = ShareStore(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = FakeGatewayClient(ready: ["session_authority": .bool(mode != "plain")])
        let account = client.account.id, login = UUID().uuidString
        let ledger = Ledger(), bot = ShareSamples.bot(), input = "hq-share-" + UUID().uuidString.lowercased()
        let params: [String: Any] = ["session_id": bot.session, "submission_id": input, "profile": bot.profile,
                                     "text": "@file:/sample/blue.txt\n\nBlue", "queued": true,
                                     "attachments": [["path": "/sample/sky.jpg", "mime": "image/jpeg"]]]
        let next = mode == "session" ? "changed" : bot.session
        client.onCall { method, p in
            if method == "profiles.list" {
                return ["profiles": [["name": "ivy", "display_name": "Ivy", "canonical_session": ["id": .string(next)]]]]
            }
            if method == "session.resume" { return ["session_id": .string(bot.session)] }
            guard method == "prompt.submit" else { return [:] }
            let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]
            let answer = try ledger.submit(object, mode: "ok")
            return try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: answer))
        }
        client.onRest { _, _ in
            try JSONSerialization.data(withJSONObject: ["session_id": bot.session, "profile": bot.profile,
                "messages": [["row_id": 9, "role": "user", "content": "Blue", "input_id": mode == "read" ? input : "older"]]])
        }
        let fresh = mode == "login" ? UUID().uuidString : login
        func recover() async {
            await ShareRecovery.drain(store: store, client: client, login: fresh, isCurrent: { true })
        }
        if mode == "kill-before" {
            await recover()
            #expect(ledger.rows.isEmpty && client.calls.isEmpty && client.restLog.isEmpty)
            return
        }
        let at = mode == "expired" ? Date().addingTimeInterval(-LiveChatSession.admissionRetention + 20) : Date()
        let record = ShareDelivery(account: account, login: login, profile: bot.profile, target: bot.session, main: true,
                                   at: at, params: try JSONSerialization.data(withJSONObject: params))
        var owner: ShareLease? = try store.begin(record)
        let file = try #require(store.deliveryFiles(account: account).first)
        #expect(ShareLease(taking: file) == nil)
        await recover()
        #expect(client.calls.isEmpty && client.restLog.isEmpty)
        if mode != "kill-before-admission" { _ = try ledger.submit(params, mode: "ok") }
        if mode == "answered" { owner?.remove() }
        if mode == "removed" { store.purgeDeliveries(account: account) }
        owner = nil // OS drops the descriptor on extension termination, also after dispatch without a return.
        if mode == "busy" {
            let competitor = try #require(ShareLease(taking: file))
            await recover()
            #expect(client.restLog.isEmpty && client.calls.isEmpty)
            withExtendedLifetime(competitor) {}
        }
        await recover()
        await recover()
        let writable = ["kill-after", "kill-before-admission", "busy"].contains(mode)
        #expect(client.calls("prompt.submit").count == (writable ? 1 : 0))
        #expect(ledger.rows.count == 1)
        if writable {
            #expect(ledger.attempts.first == ledger.attempts.last)
            #expect(client.calls("session.resume").last?.params["session_id"]?.string == bot.session)
        }
        if mode == "read" || writable || mode == "removed" || mode == "answered" {
            #expect(store.deliveryFiles(account: account).isEmpty)
        }
    }

    @Test func aLockIsLetGoOnce() throws {
        let folder = ShareTemp.folder("share-lease"), store = ShareStore(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = try store.begin(ShareDelivery(account: "a", login: "l", profile: "ivy", target: "t", main: true,
                                                  at: Date(), params: Data()))
        let file = try #require(store.deliveryFiles(account: "a").first)
        owner.release()
        owner.release()
        owner.remove()   // no longer its to remove
        #expect(!owner.current && ShareLease(taking: file)?.record() != nil)
    }

    @Test(arguments: ["sheet", "shortcut", "logout", "moved", "downgrade", "before", "cancel", "torndown", "refused"])
    func senderHandsOffExactlyOnce(_ mode: String) async throws {
        let folder = ShareTemp.folder("share-handoff"), store = ShareStore(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let gateway = ShareStubGateway(), bot = ShareSamples.bot(), login = UUID().uuidString, ledger = Ledger()
        let saved = ShareDeliveryTests.login(gateway, id: login), roster = gateway.roster()
        let account = gateway.url + "|" + roster.username
        try store.save(roster)
        gateway.sessionAuthority = true
        gateway.onRPC { [weak gateway] method, params in
            if method == "session.resume" {
                if mode == "before" { throw ShareFailure.timedOut }
                return ["session_id": bot.session]
            }
            if method == "profiles.list" { return ["profiles": [["name": "ivy", "canonical_session": ["id": mode == "moved" ? "next" : bot.session]]]] }
            guard method == "prompt.submit" else { return nil }
            let file = try #require(store.deliveryFiles(account: account).first)
            #expect(ShareLease(taking: file) == nil)
            if mode == "logout" { saved.set(nil); store.purgeDeliveries(account: account) }
            if mode == "refused" { throw ShareFailure.refused("No.") }
            if mode == "downgrade" { gateway?.sessionAuthority = false }
            return try ledger.submit(params, mode: "always")
        }
        let sender = gateway.sender(saved)
        let stop = ShareStop(), running = ShareTaskBox()
        if mode == "cancel" || mode == "torndown" {
            gateway.onRPC { method, params in
                if method == "session.resume" { return ["session_id": bot.session] }
                guard method == "prompt.submit" else { return nil }
                _ = try ledger.submit(params, mode: "ok")
                if mode == "cancel" { stop.stop() }
                running.cancelNow()
                throw URLError(.networkConnectionLost)
            }
            var request = ShareRequest(bot: bot, message: "Blue")
            request.recovery = store
            request.stop = stop
            let task = Task { [request] in
                try await Task.sleep(for: .milliseconds(50))
                return try await sender.send(request, roster: roster)
            }
            running.hold(task)
            _ = await task.result
            #expect(ledger.rows.count == 1 && ledger.attempts.count == 1)
            #expect(store.deliveryFiles(account: account).count == (mode == "cancel" ? 0 : 1))
            return
        }
        do {
            if mode == "shortcut" {
                _ = try await AskBotIntent.send(profile: bot.profile, name: bot.name, message: "Blue", wait: false,
                                                account: roster.account, sender: sender, known: roster, recovery: store)
            } else {
                var request = ShareRequest(bot: bot, message: "Blue")
                request.recovery = store
                _ = try await sender.send(request, roster: roster)
            }
            Issue.record("An unanswered prompt isn't a success")
        } catch {
            let failure = (error as? AskBotError)?.shareFailure ?? error as? ShareFailure
            if mode == "before" { #expect(failure == .timedOut) }
            else if mode == "refused" { #expect(failure == .refused("No.")) }
            else if mode == "logout" { #expect(failure == .unconfirmed) }
            else { #expect(failure == .waitingForApp || failure == .unconfirmed) }
        }
        let files = store.deliveryFiles(account: account)
        if ["before", "logout", "refused"].contains(mode) {
            #expect(files.isEmpty && ledger.rows.count == (mode == "logout" ? 1 : 0))
            return
        }
        #expect(ledger.rows.count == 1)
        #expect(ledger.attempts.count == (["moved", "downgrade"].contains(mode) ? 1 : 3))
        #expect(ledger.attempts.first == ledger.attempts.last)
        let file = try #require(files.first)
        let claim = try #require(ShareLease(taking: file))
        let frozen = try #require(claim.record())
        #expect(frozen.account == account && frozen.login == login && frozen.target == bot.session)
        let prompt = try #require(try JSONSerialization.jsonObject(with: frozen.params) as? [String: Any])
        #expect(prompt["attachments"] is NSNull)
        let directory = try file.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(directory.isExcludedFromBackup == true)
        let data = try JSONSerialization.data(withJSONObject: try JSONSerialization.jsonObject(with: frozen.params), options: [.sortedKeys])
        #expect(data == ledger.attempts.first)
        let savedText = try String(contentsOf: file, encoding: .utf8)
        #expect(!savedText.contains("accessToken") && !savedText.contains("cookie") && !savedText.contains("hermes_session"))
        #expect(ShareLease(taking: file) == nil)
        claim.release()

        let source = GatewayAccount(id: account, baseURL: URL(string: gateway.url)!, kind: .password,
                                    username: roster.username, label: "Share")
        let app = FakeGatewayClient(account: source, ready: ["session_authority": .bool(mode != "downgrade")])
        app.onCall { method, params in
            if method == "profiles.list" {
                let selected = mode == "moved" ? "next" : bot.session
                return ["profiles": [["name": "ivy", "display_name": "Ivy", "canonical_session": ["id": .string(selected)]]]]
            }
            if method == "session.resume" { return ["session_id": .string(bot.session)] }
            guard method == "prompt.submit" else { return [:] }
            let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(params)) as! [String: Any]
            let answer = try ledger.submit(object, mode: "ok")
            return try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: answer))
        }
        await ShareRecovery.drain(store: store, client: app, login: login, isCurrent: { true })
        await ShareRecovery.drain(store: store, client: app, login: login, isCurrent: { true })
        let mayWrite = mode == "sheet" || mode == "shortcut"
        #expect(app.calls("prompt.submit").count == (mayWrite ? 1 : 0))
        #expect(ledger.rows.count == 1 && ledger.attempts.first == ledger.attempts.last)
        if mayWrite { #expect(store.deliveryFiles(account: account).isEmpty) }
    }
}
