import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) struct ShareDeliveryTests {
    // One principal per gateway. Losing a reply is not losing the admission, even once terminal.
    nonisolated final class Ledger: @unchecked Sendable {
        let lock = NSLock()
        var attempts: [Data] = []
        var rows: [String: Data] = [:]
        func submit(_ params: [String: Any], mode: String) throws -> [String: Any] {
            try lock.withLock {
                let frozen = try JSONSerialization.data(withJSONObject: params, options: [.sortedKeys])
                attempts.append(frozen)
                let id = params["submission_id"] as? String ?? UUID().uuidString
                let target = params["session_id"] as? String ?? ""
                let key = target + ":" + id
                if mode == "again", attempts.count == 2 { throw URLError(.networkConnectionLost) }
                if mode == "before", attempts.count == 1 { throw URLError(.networkConnectionLost) }
                if let original = rows[key], original != frozen { throw ShareFailure.refused("admission_conflict") }
                rows[key] = frozen
                if mode == "always" || (mode != "ok" && attempts.count == 1) {
                    if mode == "empty" { return [:] }
                    if mode == "mismatch" { return ["status": "started", "admission_id": "wrong", "ref": ["session_id": "other"]] }
                    if mode == "timeout" { throw ShareFailure.timedOut }
                    throw URLError(.networkConnectionLost)
                }
                return ["status": "terminal", "outcome": "completed", "admission_id": "saved-" + id,
                        "ref": ["session_id": target, "profile_id": "ivy"]]
            }
        }
    }

    nonisolated static func login(_ gateway: ShareStubGateway, id: String) -> MemoryShareKeychain {
        var saved = ShareSamples.item(url: gateway.url)
        var accounts = saved["accounts"] as! [[String: Any]]
        accounts[0]["sessionIncarnation"] = id
        saved["accounts"] = accounts
        return MemoryShareKeychain(json: saved)
    }

    @Test(arguments: ["timeout", "before", "after", "empty", "mismatch", "media", "alias", "again", "plain", "ok"])
    func oneAdmission(_ mode: String) async throws {
        let gateway = ShareStubGateway(), ledger = Ledger(), bot = ShareSamples.bot()
        let folder = ShareTemp.folder("share-settle")
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = Self.login(gateway, id: UUID().uuidString)
        gateway.sessionAuthority = mode != "plain"
        gateway.onRPC { method, params in
            if method == "session.resume" {
                #expect(params["session_id"] as? String == bot.session)
                return ["session_id": mode == "alias" ? "local-original" : bot.session]
            }
            if method == "profiles.list" { return ["profiles": [["name": bot.profile, "canonical_session": ["id": bot.session]]]] }
            guard method == "prompt.submit" else { return nil }
            return try ledger.submit(params, mode: mode)
        }
        let files: [ShareAttachment] = mode != "media" ? [] : [
            .init(kind: .image, file: ShareTemp.file("blue.jpg", bytes: 42, in: folder), name: "blue.jpg"),
            .init(kind: .file, file: ShareTemp.file("sky.txt", bytes: 12, in: folder), name: "sky.txt")]
        for _ in 0..<(mode == "ok" ? 2 : 1) {
            var request = ShareRequest(bot: bot, message: "Blue", attachments: files)
            request.recovery = ShareStore(folder: folder)
            try request.recovery?.save(gateway.roster())
            do {
                let answer = try await gateway.sender(saved).send(request, roster: gateway.roster())
                #expect(answer.status == "terminal" && mode != "plain")
            } catch {
                #expect(mode == "plain" && error as? ShareFailure == .unconfirmed)
            }
        }
        #expect(ledger.rows.count == (mode == "ok" ? 2 : 1))
        #expect(ledger.attempts.count == (mode == "plain" ? 1 : mode == "again" ? 3 : 2))
        if mode != "ok" { #expect(ledger.attempts.first == ledger.attempts.last) }
        if mode != "plain" && mode != "ok" { #expect(gateway.count("session.resume") == ledger.attempts.count) }
        if mode == "media" {
            #expect(gateway.count("image.attach_bytes") == 1 && gateway.count("file.attach") == 1)
            let first = try #require(ledger.attempts.first)
            let p = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
            #expect((p["attachments"] as? [[String: String]])?.first?["path"]?.contains("blue.jpg") == true)
            #expect((p["text"] as? String)?.contains("sky.txt") == true)
        }
    }

    @Test func noInvitationToDuplicate() {
        #expect(ShareFailure.unconfirmed.message == "Couldn’t tell if this arrived.")
        #expect(AskBotError.words(.unconfirmed, bot: "Ivy").deliveryNotice == ShareFailure.unconfirmed.message)
        #expect(AskBotError.words(.waitingForApp, bot: "Ivy").deliveryNotice == "Open HQ within an hour to finish sending. After that, use Send Again in the chat.")
        #expect(AskBotError.words(.timedOut, bot: "Ivy").deliveryNotice == nil)
    }
}
