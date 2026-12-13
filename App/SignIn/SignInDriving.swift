// What the sign-in screen needs from the network layer. Integration adapts the real Net module (Probe, AuthSession,
// NousSignIn) to this protocol; the screen never sees a cookie, token or URLSession.

import Foundation

protocol SignInDriving: AnyObject {
    /// Unauthenticated `GET <address>/api/status` (spec 01 §4.1): which ways in the address offers.
    /// Never throws: an unreachable or unknown address answers `reachable: false`.
    func probe(_ address: String) async -> SignInOptions
    /// Typed sign-in (spec 01 §5.1). Throws `SignInError` (or a URLError/HTTPError, mapped by `SignInCopy`).
    func signInWithPassword(address: String, username: String, password: String) async throws
    /// Sign in with Nous (spec 01 §6.1): the system sheet, the loopback catch, the bearer pair.
    func signInWithNous(address: String) async throws

    // [onboarding] Added with defaults (below), so a driver written before them still conforms.
    /// The same sign-ins with the form's optional Name (docs/spec/3x-onboarding.md §5.13): kept on this phone as the
    /// account's label, never sent to the gateway.
    func signInWithPassword(address: String, username: String, password: String, label: String?) async throws
    func signInWithNous(address: String, label: String?) async throws
    /// After a sign-in succeeded: is this Hermes new enough (§5.14)? One read of its status; `.unknown` never blocks.
    func compatibility() async -> GatewayCompatibility

    // [cf-access] Also with defaults (public issue #37).
    /// The Cloudflare Access token the form holds (nil: none): every later probe and sign-in carries it, and a
    /// sign-in saves it with the gateway.
    func useAccess(_ access: CloudflareAccess?)
    /// The token already saved with a gateway at this address, for the form to start from.
    func savedAccess(for address: String) -> CloudflareAccess?

    // [openclaw] OpenClaw gateway sign-in (with default stub so Hermes-only test fakes keep compiling).
    func signInWithOpenClaw(address: String, token: String?, password: String?, label: String?, existingKey: Data?) async throws
    func signInWithOpenClaw(address: String, token: String?, bootstrapToken: String?, password: String?,
                            label: String?, existingKey: Data?, limitedAccess: Bool) async throws

    // [ssh] A Hermes reached through an SSH tunnel (docs/spec/3x-onboarding.md §20), also with defaults.
    /// This device's SSH key as the line for `~/.ssh/authorized_keys`; nil when it can't be read right now.
    func sshPublicKey() -> String?
    /// The identity the computer at that SSH address shows, and whether a saved gateway already trusts it.
    func sshHostKey(_ target: SSHTarget) async throws -> (key: String, known: Bool)
    /// Brings the tunnel up (this device's key, or `password` once) and signs in to the Hermes at its end.
    func signInOverSSH(_ target: SSHTarget, hostKey: String, password: String?, label: String?) async throws
}

extension SignInDriving {
    func signInWithPassword(address: String, username: String, password: String, label: String?) async throws {
        try await signInWithPassword(address: address, username: username, password: password)
    }
    func signInWithNous(address: String, label: String?) async throws { try await signInWithNous(address: address) }
    func compatibility() async -> GatewayCompatibility { .compatible }
    func useAccess(_ access: CloudflareAccess?) {}
    func savedAccess(for address: String) -> CloudflareAccess? { nil }
    func signInWithOpenClaw(address: String, token: String?, password: String?, label: String?, existingKey: Data?) async throws {
        throw SignInError("gateway-error", detail: String(localized: "OpenClaw sign-in is not available."))
    }
    func signInWithOpenClaw(address: String, token: String?, bootstrapToken: String?, password: String?,
                            label: String?, existingKey: Data?, limitedAccess: Bool) async throws {
        guard bootstrapToken == nil, !limitedAccess else {
            throw SignInError("gateway-error", detail: String(localized: "This connection does not support setup codes."))
        }
        try await signInWithOpenClaw(address: address, token: token, password: password, label: label, existingKey: existingKey)
    }
    func sshPublicKey() -> String? { nil }
    func sshHostKey(_ target: SSHTarget) async throws -> (key: String, known: Bool) {
        throw SignInError("gateway-error", detail: String(localized: "SSH sign-in is not available."))
    }
    func signInOverSSH(_ target: SSHTarget, hostKey: String, password: String?, label: String?) async throws {
        throw SignInError("gateway-error", detail: String(localized: "SSH sign-in is not available."))
    }
}

nonisolated struct SignInOptions: Sendable, Equatable {
    var reachable: Bool
    var offersNous: Bool
    var offersPassword: Bool
    /// Optional plain-language note about the address (shown calmly under the field, never as an error).
    var message: String?
    /// [own-login] The browser button's words when the gateway signs in with its own login provider rather than Nous
    /// ("Sign in with Single Sign-On"); nil for Nous. The browser way in is then this one.
    var ownLoginTitle: String?
    /// [cf-access] The address answered with Cloudflare Access's own sign-in: it needs a service token, or did not
    /// take the one the form holds.
    var behindAccess = false
    /// [macpass-settings r3] Not reachable as Hermes, but the address did answer (without listing its ways in).
    var answered = false
    /// [openclaw] Probe detected an OpenClaw gateway (`GET /healthz`).
    var isOpenClaw = false

    init(reachable: Bool, offersNous: Bool, offersPassword: Bool, message: String? = nil, ownLoginTitle: String? = nil,
         behindAccess: Bool = false, answered: Bool = false, isOpenClaw: Bool = false) {
        self.reachable = reachable; self.offersNous = offersNous; self.offersPassword = offersPassword; self.message = message
        self.ownLoginTitle = ownLoginTitle; self.behindAccess = behindAccess; self.answered = answered; self.isOpenClaw = isOpenClaw
    }

    /// Some sign-in in the browser sheet: Nous, or the gateway's own login.
    var offersBrowser: Bool { offersNous || ownLoginTitle != nil }
}

/// A sign-in failure as one of spec 01 §18's stable codes ("auth-rejected", "unreachable", "nous-cancelled"…).
nonisolated struct SignInError: Error, Sendable, Equatable {
    var code: String
    var detail: String?
    /// [openclaw] When `code == "pairing-required"`, the gateway's pairing request id to approve.
    var pairingRequestId: String? = nil
    var retryAfter: TimeInterval?
    init(_ code: String, detail: String? = nil, pairingRequestId: String? = nil, retryAfter: TimeInterval? = nil) {
        self.retryAfter = retryAfter
        self.code = code; self.detail = detail; self.pairingRequestId = pairingRequestId
    }
}

extension SignInWays {
    /// unknown → both; Nous only → nous; password only → password; both or neither → both.
    nonisolated init(_ options: SignInOptions?) {
        guard let options, options.reachable else { self = .both; return }
        if options.offersBrowser && !options.offersPassword { self = .nous }
        else if options.offersPassword && !options.offersBrowser { self = .password }
        else { self = .both }
    }
}

/// The form's words (`W:src/connection-startup.ts:44-71`, `W:src/connection-ways.ts:5-13,33-42`).
nonisolated enum SignInCopy {
    static var device: String { DeviceWord.name }   // [m9/ipad]

    static let messages: [String: String] = [
        "auth-rejected": String(localized: "Hermes didn’t accept that username or password."),
        "no-password": String(localized: "No password sign-in here: try Sign in with Nous, or add HERMES_DASHBOARD_BASIC_AUTH_USERNAME and HERMES_DASHBOARD_BASIC_AUTH_PASSWORD to ~/.hermes/.env on the computer running Hermes and restart the Hermes dashboard."),
        "signed-out": String(localized: "Sign in to Hermes to continue."),
        "session-ended": String(localized: "Your session on this Hermes ended. Enter your password to sign in again."),
        "insecure-url": String(localized: "Use an https:// address. Plain http:// works only for private addresses: your local network, a VPN such as Tailscale or WireGuard, and names ending in .local, .lan, .internal or .home.arpa."),
        "tailscale-ip": String(localized: "\(device) allows plain http:// to a Tailscale machine only by its name. Use the Tailscale name of the computer running Hermes (in the Tailscale app, like mac-mini.tailnet-name.ts.net) instead of its 100.x address, or use https://."),
        "invalid-url": String(localized: "Enter the full address, like https://my-mac.tail1234.ts.net."),
        "missing-fields": String(localized: "Enter the address, username and password."),
        "unreachable": String(localized: "Can’t reach that address. Check that it’s typed right and that the computer running Hermes is on. If you use Tailscale, check that it’s on here too."),
        "timeout": String(localized: "Hermes didn’t answer in time. Check that the computer running it is on and awake, and that Tailscale is on if you use it."),
        "tls": String(localized: "\(device) doesn’t trust the HTTPS certificate at this address. Use a certificate from a public authority, such as Tailscale HTTPS."),
        "not-hermes": String(localized: "That address answered, but it isn’t Hermes. Check the address, including any :port at the end."),
        "not-openclaw": String(localized: "That address answered, but it isn’t an OpenClaw gateway. Check the address, including :18789."),
        "pairing-required": String(localized: "Approve this \(device) on your OpenClaw gateway, then tap Resume After Approval."),
        "bootstrap-token-invalid": String(localized: "That setup code expired or was already used. Run /pair qr in your OpenClaw chat or openclaw qr in your terminal for a fresh code."),
        "rate-limited": String(localized: "Hermes is limiting sign-in attempts. Wait a minute, then try again."),
        "keychain-locked": String(localized: "Unlock your \(device), then try again."),
        "keychain-unreadable": String(localized: "Your saved sign-in couldn’t be read. Sign in again."),
        "keychain-unavailable": String(localized: "\(device) couldn’t open your saved sign-in. Try again."),
        "gateway-error": String(localized: "Couldn’t sign in. Check the Hermes address and try again."),
        "tailscale-off": String(localized: "Turn on Tailscale to reach your Hermes, then try again."),
        "gateway-outdated": String(localized: "\(HostWord.sentence) runs a version of Hermes that’s too old for HQ. Update Hermes on it, then try again."),
        "host-rejected": String(localized: "Hermes doesn’t accept connections at this address yet. On the computer running Hermes, set HERMES_DASHBOARD_PUBLIC_URL in ~/.hermes/.env to this exact address, restart the Hermes dashboard, then try again."),
        "nous-unavailable": String(localized: "This Hermes doesn’t offer Sign in with Nous yet. Sign in with its username and password, or finish the Mac setup: \(DeviceWord.tap) Need help connecting? below."),
        "nous-cancelled": "",
        "nous-failed": String(localized: "Nous sign-in didn’t finish. Try again."),
        "not-owner": String(localized: "This Nous account isn’t allowed in. \(DeviceWord.Tap) Use Another Nous Account and sign in with the one this Hermes was set up with."),
    ]

    /// [cf-access] The form's Cloudflare Access part (public issue #37).
    enum Access {
        static let open = String(localized: "Behind Cloudflare Access?")
        static let title = "Cloudflare Access"
        static let clientId = String(localized: "Client ID"), clientSecret = String(localized: "Client Secret")
        static var footnote: String { String(localized: "A service token from Cloudflare Zero Trust. It stays in this \(device)’s Keychain and goes only to this address.") }
        static let needed = String(localized: "This address is behind Cloudflare Access. Enter a service token’s Client ID and Client Secret to reach it.")
        static let refused = String(localized: "Cloudflare Access didn’t take this service token. Check the Client ID and Client Secret, and that the token is allowed for this address.")
    }

    /// Under the address when the probe got no answer (UX study #130); the full form stays, as the probe can be wrong.
    static let unreachableNote = String(localized: "Can’t reach this address right now. Check that it’s typed right, or sign in anyway.")
    /// [macpass-settings r3] The address answered but didn't say how it signs in: it was reached, so never "can't reach".
    static let unansweredWaysNote = String(localized: "This address answered, but didn’t say how to sign in. Check the address, including any :port at the end, or sign in anyway.")

    /// The calm note under the address once the probe settled (nil: none). `hasAccess`: the form holds a Cloudflare
    /// Access token.
    static func probeNote(_ options: SignInOptions, hasAccess: Bool) -> String? {
        if options.reachable { return nil }
        if options.behindAccess { return hasAccess ? Access.refused : Access.needed }
        if let message = options.message { return message }
        return options.answered ? unansweredWaysNote : unreachableNote
    }

    /// The stable code for any error a driver throws.
    static func code(for error: Error) -> String {
        if let error = error as? SignInError { return messages[error.code] != nil ? error.code : "gateway-error" }
        if error is CancellationError { return "nous-cancelled" }
        if let http = error as? HTTPError {
            switch http.status {
            case 401, 403: return "auth-rejected"
            case 429: return "rate-limited"
            default: return "gateway-error"
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return "timeout"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet, .networkConnectionLost,
                 .internationalRoamingOff, .dataNotAllowed:
                return "unreachable"
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .secureConnectionFailed, .clientCertificateRejected:
                return "tls"
            case .badURL, .unsupportedURL: return "invalid-url"
            case .cancelled, .userCancelledAuthentication: return "nous-cancelled"
            default: return "gateway-error"
            }
        }
        return "gateway-error"
    }

    /// What the form says for a failure ("" for a cancelled Nous sheet: nothing to say). A code the form has its own
    /// words for says those; any other `SignInError` says the Net module's plain words it carries (`detail`, from
    /// `GatewayFailure.message`: "You're offline…", "Hermes isn't answering right now…").
    static func message(for error: Error) -> String {
        if let error = error as? SignInError, messages[error.code] == nil, let detail = error.detail, !detail.isEmpty {
            return detail
        }
        return messages[code(for: error)] ?? messages["gateway-error"]!
    }

    /// [openclaw] Copy for the OpenClaw gateway onboarding, QR / setup code, and device pairing UI.
    enum OpenClaw {
        static let addressLabel = String(localized: "OpenClaw Address")
        static var addressPlaceholder: String { DeviceWord.isMac ? "ws://127.0.0.1:18789" : "wss://my-mac.tail1234.ts.net" }
        static let subtitle = String(localized: "Pair this \(DeviceWord.name) with your gateway to use your OpenClaw agents in HQ.")
        static let footnote = String(localized: "HQ keeps your device key and sign-in details in the \(DeviceWord.system) Keychain.")
        static let howToPairTitle = String(localized: "Get a setup code")
        static let pairChatLead = String(localized: "In your OpenClaw chat")
        static let pairChatCommand = "/pair qr"
        static let pairTerminalLead = String(localized: "Or in Terminal on the gateway computer")
        static let pairTerminalCommand = "openclaw qr"
        static let pairHint = String(localized: "Keep the code private. You can paste the entire pairing message.")
        static let scanQRButton = String(localized: "Scan QR Code")
        static let chooseQRImageButton = String(localized: "Choose QR Image")
        static let pasteCodeButton = String(localized: "Paste Code")
        static let pasteCodeTitle = String(localized: "Paste Setup Code")
        static let pasteCodePlaceholder = String(localized: "Setup code, pairing message or gateway URL")
        static let connectWithCodeButton = String(localized: "Connect with Setup Code")
        static let manualSetupButton = String(localized: "Manual Setup")
        static let nearbyTitle = String(localized: "Nearby OpenClaw Gateways")
        static let tokenLabel = String(localized: "Gateway Token")
        static let tokenPlaceholder = String(localized: "Token if required")
        static let passwordLabel = String(localized: "Gateway Password")
        static let passwordPlaceholder = String(localized: "Gateway password")
        static let connectButton = String(localized: "Connect")
        static let connecting = String(localized: "Connecting…")
        static let detectedNote = String(localized: "OpenClaw gateway detected.")
        static let sessionEnded = String(localized: "Your OpenClaw session ended. Reconnect with a new setup code or your gateway credentials.")
        static let authRejected = String(localized: "OpenClaw didn’t accept those credentials. Check the gateway token or password, or use a fresh setup code.")
        static let bootstrapTokenInvalid = String(localized: "That setup code expired or was already used. Get a new code with /pair qr or openclaw qr.")
        static let pairingTitle = String(localized: "Waiting for approval")
        static let pairingBody = String(localized: "Check that this request is for HQ on your \(DeviceWord.name), then approve it in OpenClaw chat or Terminal.")
        static let pairingAutoNote = String(localized: "HQ checks for approval every few seconds while this screen is open and when you return.")
        static let pairingConfirm = String(localized: "Resume After Approval")
        static let scanAgain = DeviceWord.isMac ? String(localized: "Choose QR Image") : String(localized: "Scan Again")
        static func pairingChatCommand(requestId: String?) -> String {
            if let id = OpenClawErrorPayload.safePairingRequestId(requestId) { return "/pair approve \(id)" }
            return "/pair approve"
        }
        static func approveCommand(requestId: String?) -> String {
            if let id = OpenClawErrorPayload.safePairingRequestId(requestId) { return "openclaw devices approve \(id)" }
            return "openclaw devices list"
        }

        static func message(for code: String) -> String {
            switch code {
            case "auth-rejected": authRejected
            case "session-ended", "signed-out": sessionEnded
            case "bootstrap-token-invalid": bootstrapTokenInvalid
            case "invalid-url", "missing-fields": String(localized: "Enter a gateway address such as \(addressPlaceholder).")
            case "insecure-url", "tailscale-ip": String(localized: "Use wss:// for a public gateway. An unencrypted ws:// address only works on a private network.")
            case "unreachable", "timeout", "unavailable": String(localized: "Can’t reach OpenClaw. Check that the gateway is running and that the address and port match your setup.")
            case "network": String(localized: "You’re offline. Connect to a network and try again.")
            case "tls": String(localized: "This \(DeviceWord.name) couldn’t verify the gateway’s certificate. Check that the address matches its secure hostname.")
            case "tailscale-off": String(localized: "Turn on Tailscale to reach your OpenClaw gateway, then try again.")
            case "blocked": String(localized: "A proxy or firewall blocked the connection. If the gateway uses Cloudflare Access, enter its service token.")
            case "rate-limited": String(localized: "OpenClaw is limiting connection attempts. Wait a minute, then try again.")
            case "keychain-locked", "keychain-unavailable", "keychain-unreadable", "not-openclaw":
                SignInCopy.messages[code] ?? String(localized: "Couldn’t connect to OpenClaw.")
            default: String(localized: "Couldn’t connect to OpenClaw. Check your gateway address and authentication settings.")
            }
        }
    }

    /// Failures that mark the address field (`invalidField`, `connection-startup.ts:90-97`).
    static func marksAddress(_ code: String) -> Bool {
        ["insecure-url", "tailscale-ip", "invalid-url", "unreachable", "timeout", "tls", "not-hermes", "not-openclaw"].contains(code)
    }

    /// Failures that mark the password field: the gateway turned the password down.
    static func marksPassword(_ code: String) -> Bool { code == "auth-rejected" || code == "session-ended" }

    /// [own-login] The words for a gateway that signs in with its own login provider (self-hosted OIDC), not Nous.
    enum OwnLogin {
        static let subtitleOnly = String(localized: "This Hermes uses its own sign-in page. Use the account it was set up with.")
        static let subtitleBoth = String(localized: "This Hermes has its own sign-in page, and a username and password.")
        static let footnote = String(localized: "You sign in on your own sign-in page, in a secure sheet; HQ never sees that password. Your session stays in \(DeviceWord.system) Keychain to reconnect.")
        static let messages: [String: String] = [
            "nous-failed": String(localized: "The sign-in didn’t finish. Try again."),
            "not-owner": String(localized: "This account isn’t allowed in. Sign in with the one this Hermes was set up for."),
            "nous-unavailable": String(localized: "This Hermes doesn’t offer a browser sign-in to apps. Sign in with its username and password."),
        ]
    }

    static func subtitle(_ ways: SignInWays?, ownLogin: Bool) -> String {
        guard ownLogin else { return subtitle(ways) }
        switch ways {
        case .nous: return OwnLogin.subtitleOnly
        case .both: return OwnLogin.subtitleBoth
        default: return subtitle(ways)
        }
    }

    static func footnote(_ ways: SignInWays?, ownLogin: Bool) -> String {
        ownLogin && ways == .nous ? OwnLogin.footnote : footnote(ways)
    }

    /// A failure's words; with the gateway's own login, the ones that would name Nous say what happened instead.
    static func message(for error: Error, ownLogin: Bool) -> String {
        if ownLogin, let words = OwnLogin.messages[code(for: error)] { return words }
        return message(for: error)
    }

    static func subtitle(_ ways: SignInWays?) -> String {
        switch ways {
        case .password: return String(localized: "This Hermes uses a username and password. To sign in with your Nous account instead, it needs a one-time setup on its computer: \(DeviceWord.tap) Need help connecting? below.")
        case .nous: return String(localized: "This Hermes uses Nous sign-in. Use the Nous account it was set up with.")
        default: return String(localized: "Paste or type the address of your Hermes, then sign in.")
        }
    }

    /// [nous-different-account] Under Sign in with Nous: a private sheet, so Safari's saved Nous login can't pick the
    /// account.
    static let otherNousAccount = String(localized: "Use Another Nous Account")

    static func footnote(_ ways: SignInWays?) -> String {
        ways == .nous
            ? String(localized: "Nous handles the sign-in in a secure sheet; HQ never sees your Nous password. Your session stays in \(DeviceWord.system) Keychain to reconnect.")
            : String(localized: "HQ keeps your session in \(DeviceWord.system) Keychain to reconnect. Your password is never stored.")
    }
}

/// The address as typed → what is probed and signed in to (`W:src/connection-startup.ts:96-121`): a scheme typed in
/// any case is lowered; with none, `http://` for local and Tailscale hosts, else `https://`.
nonisolated enum SignInAddress {
    static func isWebSocket(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.hasPrefix("ws://") || text.hasPrefix("wss://")
    }

    static func normalize(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return value }
        if let range = value.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) {
            return value[range].lowercased() + value[range.upperBound...]
        }
        let host: String
        if value.hasPrefix("["), let close = value.firstIndex(of: "]") {
            host = String(value[...close])
        } else {
            host = String(value.split(whereSeparator: { "/:?#".contains($0) }).first ?? "")
        }
        return (isLocalHost(host) ? "http://" : "https://") + value
    }

    /// The address in pasted text. People copy Hermes's whole reply ("Here it is: https://my-mac.tail1234.ts.net. Paste
    /// it into…"), so the first link in it is the address; a line with no link is taken as typed.
    static func pasted(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: \.isWhitespace) else { return text }
        // A pairing message can also contain the public URL. Preserve the setup token for the structured parser.
        if OpenClawSetupCode.structuredResult(text) != nil { return text }
        for pattern in ["[A-Za-z][A-Za-z0-9+.-]*://[^\\s<>\"“”]+", "[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)*\\.ts\\.net(:[0-9]+)?"] {
            guard let range = text.range(of: pattern, options: .regularExpression) else { continue }
            var found = String(text[range])
            while let last = found.last, ".,;:!?)]}'’*_`".contains(last) { found.removeLast() }
            if !found.isEmpty { return found }
        }
        return text
    }

    /// Whether the probe should be asked at all: text that looks like `host.tld`, `ws(s)://...`, or `localhost[:port]`.
    static func looksLikeAddress(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: "^((https?|wss?)://)?[^\\s/]+\\.[^\\s/]+", options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        return trimmed.range(of: "^((https?|wss?)://)?localhost(:[0-9]+)?(/.*)?$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isASCIIDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }

    /// Plain http:// is for networks the user controls (`localGatewayHost`, `connection-startup.ts:101-114`).
    static func isLocalHost(_ raw: String) -> Bool {
        var host = raw.lowercased()
        if host.hasPrefix("[") { host.removeFirst() }
        if host.hasSuffix("]") { host.removeLast() }
        if host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty { return false }
        if host.contains(":") {
            return host == "::1" || host.range(of: "^(fe[89ab][0-9a-f]|f[cd][0-9a-f]{2}):", options: .regularExpression) != nil
        }
        // ASCII digits only, as the web's `\d{1,3}`: `Character.isNumber` is also true for "١" or "²", which `Int`
        // can't read (an address typed in Arabic-Indic digits used to crash here).
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        if octets.count == 4, octets.allSatisfy({ !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(Self.isASCIIDigit) }) {
            let n = octets.compactMap { Int($0) }
            guard n.count == 4, !n.contains(where: { $0 > 255 }) else { return false }
            let (a, b) = (n[0], n[1])
            return a == 127 || a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
                || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
        }
        if host.allSatisfy({ Self.isASCIIDigit($0) || $0 == "." }) { return false }
        return host == "localhost" || !host.contains(".") || host.hasSuffix(".local") || host.hasSuffix(".ts.net")
            || GatewayAddress.privateNameSuffixes.contains(where: host.hasSuffix)   // [own-vpn]
    }
}