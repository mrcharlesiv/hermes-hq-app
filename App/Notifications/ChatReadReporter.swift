// The read signal belongs to the displayed chat's gateway, not the push registrar.
import Foundation

@MainActor final class ChatReadReporter {
    struct Target {
        let chat: ViewingRules.Chat
        let client: any GatewayClient

        func matches(_ other: Target?) -> Bool {
            client === other?.client && chat == other?.chat
        }
    }

    private(set) var reported: Target?
    private(set) var accounts: Set<String> = []
    private var absentUntil: [String: Date] = [:]
    private var routes: [String: String] = [:]
    private var clients: [String: WeakBox<AnyObject>] = [:]
    private var retired: [String: [WeakBox<AnyObject>]] = [:]
    private var versions: [String: Int] = [:]

    /// A fresh sign-in may retry a previously absent plugin. Retired client
    /// instances stay fenced; a replacement client is eligible automatically.
    func resume(account: String) { absentUntil[account] = nil }

    /// Fence pending intents synchronously, before waiting for an in-flight call.
    func invalidate(account: String, candidate: Target?) {
        versions[account, default: 0] += 1
        var old = (retired[account] ?? []).filter { $0.value != nil }
        if let client = clients[account]?.value { old.append(WeakBox(client)) }
        if let candidate, candidate.client.account.id == account {
            old.append(WeakBox(candidate.client as AnyObject))
        }
        retired[account] = old
    }

    /// ViewingBeat serializes withdrawals with updates, while the old client is still alive.
    func clear(account: String? = nil) async {
        guard let old = reported, account == nil || old.client.account.id == account else { return }
        reported = nil
        _ = await send(old.client, method: "DELETE", body: nil)
    }

    /// Re-sample visibility after every suspension, including route fallback.
    func update(_ target: Target?, latest: @escaping () -> Target?) async {
        let account = target?.client.account.id ?? ""
        if let target {
            accounts.insert(account)
            clients[account] = WeakBox(target.client as AnyObject)
        }
        let version = versions[account, default: 0]
        let current = {
            guard let target else { return false }
            return self.versions[account, default: 0] == version
                && !(self.retired[account] ?? []).contains { $0.value === (target.client as AnyObject) }
                && target.matches(latest())
        }
        if let old = reported, target == nil || old.client !== target?.client {
            await clear()
        }
        guard let target, current(), !target.chat.session.isEmpty,
              !target.chat.profile.isEmpty, target.chat.profile != "all", target.chat.profile != "*",
              target.client.capabilities.contains(.pushRelay) else { return }
        guard Date() >= (absentUntil[account] ?? .distantPast) else { return }
        let body: [String: Any] = ["session": target.chat.session, "profile": target.chat.profile, "ttl": ViewingRules.ttl]
        let status = await send(target.client, method: "PUT", body: body, allowed: current)
        if status == 404 || status == 405 { absentUntil[account] = Date().addingTimeInterval(3600) }
        // Track even a PUT overtaken by retirement: retirement must withdraw it.
        if status == 200 { reported = target }
    }

    private func send(_ client: any GatewayClient, method: String, body: [String: Any]?,
                      allowed: () -> Bool = { true }) async -> Int {
        let account = client.account.id
        for route in PushPolicy.routes(preferring: routes[account]) {
            guard allowed() else { return 0 }
            let answer = await AppModel.pushCall(client, path: route + "/viewing/" + PushRegistrar.deviceID,
                                                 method: method, body: body)
            if answer.status != 404 {
                if answer.status == 200 { routes[account] = route }
                return answer.status
            }
        }
        return 404
    }
}
