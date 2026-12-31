import Foundation

/// The active settings hub cannot publish for a secondary account. A linked chat
/// borrows only its own authorized connection and changes one key under CAS.
@MainActor final class LinkedWaitSync {
    private weak var chat: LiveChatSession?
    private let store: TeammateWaitsStore
    private var pulling = false
    private var publishPending = false
    private var lastRead: ContinuousClock.Instant?

    init(chat: LiveChatSession, store: TeammateWaitsStore) {
        self.chat = chat
        self.store = store
    }

    private func authorized(_ chat: LiveChatSession) -> Bool {
        chat.usesLinkedDraft && chat.validateLinkedSend != nil && !chat.linkedDeliveryClosed
            && !chat.client.isShutDown && chat.account.id == store.accountId && chat.client.account.id == store.accountId
            && !chat.account.locallyReadOnly && !chat.account.isOpenClaw && chat.deliveryOwner()
    }

    func request(publish: Bool) {
        guard let chat, authorized(chat) else { return }
        publishPending = publishPending || publish
        guard !pulling else { return }
        if !publishPending, let lastRead, ContinuousClock.now - lastRead < .seconds(10) { return }
        pulling = true
        Task {
            defer { pulling = false }
            // Every retry first observes the remote value. A lost acknowledgement
            // is not permission to repeat a mutation against a new revision.
            for delay in [0, 250, 1_000] {
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                guard authorized(chat), !Task.isCancelled else { return }
                do {
                    if try await exchange(chat), !publishPending { return }
                } catch { if !publishPending { return } }
            }
        }
    }

    private func exchange(_ chat: LiveChatSession) async throws -> Bool {
        let client = chat.client
        let result = try await client.call("profiles.list", ["include_sessions": false], timeout: .seconds(12))
        let rows = result["profiles"]?.array?.filter { $0["name"] == "default" } ?? []
        guard authorized(chat), rows.count == 1, let row = rows.first else { return false }
        let key = GatewaySync.keyPrefix + "settings", wire = TeammateWaitsStore.stateKey
        guard let metadata = row["ui_meta"]?.object else { return false }
        let raw = metadata[key], remote = GatewaySyncEnvelope(raw)
        guard raw == nil || remote?.data.object != nil else { return false }
        var data = remote?.data.object ?? [:]
        guard data[wire] == nil || (data[wire]?["at"]?.double != nil && data[wire]?["v"] != nil) else { return false }
        lastRead = .now
        guard let merged = store.mergeLinked(data[wire]?["v"]) else { return true }
        guard publishPending || merged != data[wire]?["v"] else { return true }
        if merged == data[wire]?["v"] { publishPending = false; return true }
        guard let revisions = row["ui_meta_revisions"]?.object, raw == nil || revisions[key]?.int != nil else { return false }
        let at = max(Date().timeIntervalSince1970 * 1000, (remote?.at ?? 0) + 1, (data[wire]?["at"]?.double ?? 0) + 1)
        data[wire] = ["at": .number(at), "v": merged]
        let envelope = GatewaySyncEnvelope(at: at, by: "Phone", data: .object(data)).json
        guard try envelope.encoded().count <= GatewaySync.maxBytes, authorized(chat), !Task.isCancelled else { return false }
        publishPending = false
        do {
            let result = try await client.call("profiles.configure", ["name": "default",
                "ui_meta": .object([key: envelope]), "ui_meta_expected_revisions": .object([key: revisions[key] ?? 0])],
                timeout: .seconds(12))
            if result["applied"]?["ui_meta"] == true { return true }
            publishPending = true
            return false
        } catch {
            publishPending = true
            throw error
        }
    }
}
