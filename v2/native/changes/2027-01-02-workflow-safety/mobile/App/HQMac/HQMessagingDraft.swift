import Foundation

/// What one setup page holds until it is enabled. Nothing here is saved or shared with another Bot.
nonisolated struct HQMessagingDraft: Sendable {
    /// What leaving this page would lose.
    enum Leaving: Equatable, Sendable { case done, bot(String) }

    var fields: [String: String] = [:]
    var oauth = false
    /// Slack was opened, and its returned URL can be pasted.
    var installed = false
    var signInAgain = false

    /// Slack setup also needs the two values that come back from it.
    var ready: Bool {
        !trimmed("senders").isEmpty && (!oauth || (installed && !trimmed("callback").isEmpty && !trimmed("clientSecret").isEmpty))
    }
    var changed: Bool { installed || fields.values.contains { !$0.isEmpty } }
    func trimmed(_ key: String) -> String { fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    /// Only what the chosen way to sign in uses. The other way's fields stay on the page.
    func params(_ action: String, service: String) -> [String: JSONValue] {
        guard action != "remove" else { return [:] }
        var params: [String: JSONValue] = ["senders": .string(trimmed("senders")), "room": .string(trimmed("room"))]
        let slack = service == "slack"
        var keys = slack && oauth ? ["callback", "clientSecret"] : ["token"]
        if slack { keys.append("appToken") }
        if service == "whatsapp" { keys += ["phoneId", "appSecret", "verifyToken"] }
        if action == "install" { keys = ["clientId", "redirect"] }
        for key in keys { if let value = fields[key] { params[key] = .string(value) } }
        return params
    }

    mutating func opened() {
        installed = true
        signInAgain = false
    }
    /// Keep everything to correct a sign-in that still works. Otherwise drop its one-use URL and secret, and nothing else.
    mutating func enableFailed(_ error: any Error) {
        guard oauth, !Self.signInValid(error) else { return }
        fields["callback"] = nil
        fields["clientSecret"] = nil
        installed = false
        signInAgain = true
    }
    /// The computer says so itself, or the request never left this device.
    static func signInValid(_ error: any Error) -> Bool {
        if error is HQMacProblem { return true }
        guard let error = error as? RPCError else { return false }
        return error.isNotConnected || error.data?["signInValid"]?.bool == true
    }
}
