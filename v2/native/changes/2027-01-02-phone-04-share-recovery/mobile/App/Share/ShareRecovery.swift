import Foundation

@MainActor enum ShareRecovery {
    // Native builds have Ask Bot but no App Group or share extension.
    nonisolated static let store = ShareStore() ?? ShareStore(folder: URL.applicationSupportDirectory.appending(path: "Dispatch Share"))

    /// Settles this account's left-over shares, oldest first. Each one ends with proof (nothing to show),
    /// with the not-delivered row in its chat, or stays for the next run. `shown`: a row was written.
    static func drain(store: ShareStore, client: any GatewayClient, login: String, lost: LostSends = .shared,
                      isCurrent: () -> Bool, shown: (_ profile: String, _ chat: String) -> Void = { _, _ in }) async {
        let account = client.account
        guard !login.isEmpty, login != "legacy", !account.isOpenClaw else { return }
        func current() -> Bool {
            !Task.isCancelled && isCurrent() && !client.isShutDown && client.connectionState == .ready
        }
        // Names are random. The record says when it was made and for which chat (the lock is advisory).
        let waiting = store.deliveryFiles(account: account.id).map { file in
            (file: file, record: (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ShareDelivery.self, from: $0) })
        }.sorted { ($0.record?.at ?? .distantFuture) < ($1.record?.at ?? .distantFuture) }
        var blocked = Set<String>()   // chats whose earlier share is still being tried
        for (file, peek) in waiting {
            guard current() else { return }
            if let chat = peek?.target, blocked.contains(chat) { continue }
            guard let lease = ShareLease(taking: file) else {
                if let chat = peek?.target { blocked.insert(chat) }
                continue
            }
            defer { lease.release() }
            guard let data = lease.data() else { continue }   // unreadable for now (protected data): kept
            guard let entry = try? JSONDecoder().decode(ShareDelivery.self, from: data), entry.account == account.id,
                  let params = try? JSONDecoder().decode(JSONValue.self, from: entry.params),
                  params["session_id"]?.string == entry.target, params["profile"]?.string == entry.profile,
                  let input = params["submission_id"]?.nonEmptyString, input.hasPrefix("hq-share-"),
                  params["text"]?.string != nil, params["queued"] == .bool(true) else {
                AppLog.note("send", "share: an unreadable left-over request was removed")
                lease.remove()
                continue
            }
            func alive() -> Bool { current() && lease.current }

            /// The row first, then the record: a kill between them leaves both, and the next run finds the row.
            /// `refused`: the gateway certainly never took it, so the row may say Not Delivered.
            func giveUp(in chat: String, refused: Bool = false, conflict: Bool = false) -> Bool {
                guard alive() else { return false }
                if !lost.contains(accountId: account.id, submission: input) {
                    let typed = params["text"]?.string ?? ""
                    let files = params["attachments"]?.array?.isEmpty == false
                    lost.note(accountId: account.id, profile: entry.profile, chatId: chat, entry: .init(
                        id: input, text: typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? hqText("Attachment") : typed,
                        at: entry.at, inputId: input, ordinary: refused ? nil : true, gaveUp: refused ? nil : true,
                        payloadConflict: conflict ? true : nil, refused: refused ? true : nil,
                        refusedAttachment: refused && files ? true : nil,
                        again: refused || conflict ? nil : .init(account: account.id, login: entry.login, profile: entry.profile,
                                                                 target: entry.target, params: params),
                        files: files ? true : nil))
                }
                guard lost.flush(accountId: account.id), lost.isStored(accountId: account.id, submission: input) else { return false }
                lease.remove()
                shown(entry.profile, chat)
                return true
            }

            func settle() async -> Bool {
                // A kill after journaling but before removal: the decision already stands, even under
                // the same login or after another chat move. Never submit it or make a second row.
                if lost.contains(accountId: account.id, submission: input) { return giveUp(in: entry.target) }
                let request = HistoryRequest(storedSessionId: entry.target, profile: entry.profile, limit: 24)
                if let (page, _) = try? await HistoryAPI.fetch(client: client, request: request, features: nil),
                   page.sessionId == nil || page.sessionId == entry.target, page.profile == nil || page.profile == entry.profile,
                   page.rows.contains(where: { SendDelivery.visibleInputs($0).contains(input) }) {
                    lease.remove()
                    return true
                }
                guard alive() else { return false }
                // Signed in again: shown, never sent under the new sign-in.
                guard entry.login == login else { return giveUp(in: entry.target) }
                // Past the hour HQ stops: the row offers Send Again.
                guard entry.withinWindow else { return giveUp(in: entry.target) }
                func writable() -> Bool {
                    alive() && entry.withinWindow && !account.locallyReadOnly && ModelMutation.isAuthority(client)
                }
                guard writable(), let transport = client as? any ExactPromptClient,
                      let place = try? await place(entry, client: client, current: writable) else { return false }
                if case .moved(let chat) = place { return giveUp(in: chat) }
                guard writable(), case .here = place else { return false }
                // session_controls.submission requires a subscription on this very socket.
                let resume: JSONValue = ["session_id": .string(entry.route), "profile": .string(entry.profile),
                                         "omit_messages": true, "source": "desktop"]
                let resumed: JSONValue
                do { resumed = try await client.call("session.resume", resume, timeout: .seconds(5)) } catch {
                    return SendDelivery.isDefinite(error) ? giveUp(in: entry.target) : false
                }
                guard writable(), let session = resumed["session_id"]?.nonEmptyString else { return false }
                guard session == entry.target else { return giveUp(in: session) }
                switch await LiveChatSession.replayOutcome(params, on: transport, session: entry.target,
                                                           profile: entry.profile, current: writable) {
                case .settled: lease.remove(); return true
                case .conflict: return giveUp(in: entry.target, conflict: true)
                case .refused(let neverTaken): return giveUp(in: entry.target, refused: neverTaken)
                case .open: return false
                }
            }
            if !(await settle()) { blocked.insert(entry.target) }
        }
    }

    private enum Place { case here, moved(String), unknown }

    /// Whether the chat the share was made for is still that chat. `.moved`: it isn't, with the chat to show
    /// the row in (the Bot Chat as it is now). A list that can't be read in full says nothing.
    private static func place(_ entry: ShareDelivery, client: any GatewayClient, current: () -> Bool) async throws -> Place {
        let roster = try await LinkedBotRoster.read(client, directory: AppModel.listsCacheDirectory)
        guard current(), !roster.isEmpty else { return .unknown }
        guard let bot = roster.first(where: { $0.id == entry.profile && !$0.hidden }) else { return .moved(entry.target) }
        guard let main = try await LinkedBotRoster.primaryID(bot, client: client), current() else { return .unknown }
        if main == entry.route { return .here }
        if entry.main { return .moved(main) }
        var cursor: String?
        for _ in 0..<8 {
            let page = try await LinkedSessionDirectory.list(client, profile: entry.profile, primary: main, cursor: cursor)
            guard current() else { return .unknown }
            if page.items.contains(where: { $0.id == entry.route }) { return .here }
            guard let next = page.next, next != cursor else { return .moved(main) }
            cursor = next
        }
        return .unknown
    }
}

extension AppModel {
    /// Left-over shares of every connected gateway, each through the client it already has: the one in use,
    /// and with All Gateways on the pooled ones. Nothing is dialed or woken here.
    func recoverShares() {
        let pooled = gatewayPool.contexts.values.filter { $0.status != .sleepingCloud && $0.account.id != account?.id }.compactMap(\.client)
        for client in [client].compactMap({ $0 }).filter({ $0.account.id == account?.id }) + pooled { recoverShares(through: client) }
    }

    private func servesShares(_ client: any GatewayClient) -> Bool {
        let id = client.account.id
        return id == account?.id ? self.client === client : gatewayPool.context(for: id)?.client === client
    }

    /// One task per account, so a gateway that is away or slow holds back only its own.
    private func recoverShares(through client: any GatewayClient) {
        let store = ShareRecovery.store, account = client.account
        guard !account.isOpenClaw, !store.deliveryFiles(account: account.id).isEmpty,
              let login = signIn.store.stored(account)?.sessionIncarnation else { return }
        let earlier = shareRecoveryTasks[account.id]
        earlier?.cancel()
        shareRecoveryTasks[account.id] = Task { @MainActor [weak self] in
            await earlier?.value
            let current: () -> Bool = {
                guard let self, !Task.isCancelled, self.servesShares(client), !self.forcedReadOnly,
                      client.connectionState == .ready else { return false }
                return self.signIn.store.stored(account)?.sessionIncarnation == login
            }
            // Launch can overlap an extension still holding its descriptor. No polling an empty inbox.
            for delay in [0, 1500, 2500, 6000, 15000, 35000] {
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                guard current() else { return }
                await ShareRecovery.drain(store: store, client: client, login: login, isCurrent: current) { profile, chat in
                    // A chat that is open now draws its row at once; any other on its next open.
                    for live in self?.screenLiveChats ?? [] where live.account.id == account.id && live.profile == profile
                        && live.storedSessionId == chat && live.openSettled { live.restoreLostSends() }
                }
                if store.deliveryFiles(account: account.id).isEmpty { return }
            }
        }
    }
}
