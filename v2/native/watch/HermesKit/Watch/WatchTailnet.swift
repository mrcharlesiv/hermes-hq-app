import Foundation

/// Whether a gateway's address can only be reached through Tailscale, which for the watch means through the iPhone:
/// the watch runs no Tailscale of its own. The same idea as the phone's `GatewayAddress.tailnetAddress`, with a
/// narrower rule for the watch: a MagicDNS name (`*.ts.net`) or an IPv4 address in Tailscale's
/// 100.64.0.0/10 range (100.64.0.0 – 100.127.255.255). IPv6 addresses and every other host are not.
nonisolated enum WatchTailnet {
    static func isTailnetHost(_ host: String) -> Bool {
        var name = host.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        if name.hasSuffix(".ts.net") { return name.count > ".ts.net".count }
        guard let octets = ipv4(name) else { return false }
        return octets[0] == 100 && (64...127).contains(octets[1])
    }

    /// The URL's host, as `isTailnetHost` reads it.
    static func isTailnet(_ url: URL) -> Bool { url.host().map(isTailnetHost) ?? false }

    /// Four dotted decimal octets, each 0...255; nil for anything else (a name, IPv6, a short or long form).
    private static func ipv4(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard (1...3).contains(part.count), part.allSatisfy({ ("0"..."9").contains($0) }), let value = Int(part), value <= 255
            else { return nil }
            octets.append(value)
        }
        return octets
    }
}
