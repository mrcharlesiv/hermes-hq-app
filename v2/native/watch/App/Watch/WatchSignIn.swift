// [watch] Which part of a saved sign-in the Apple Watch may have (#1149), and keeping it usable. The watch gets only what
// runs out by itself: a password sign-in's access cookie (12 hours unless the gateway's owner changed it) or a Nous
// access token. What renews them, the refresh cookie and the refresh token, never leaves the iPhone. A gateway behind
// Cloudflare Access, or reached through this iPhone's SSH tunnel, gives the watch no sign-in at all.
//
// The iPhone renews: when the watch asks for a handoff and a sign-in has run out, one ordinary request with the saved
// account renews it (the gateway answers with new cookies, `GatewayAuth` keeps the new pair), and the answer carries it.

import Foundation

nonisolated enum WatchSignIn {
    /// How long the watch's question waits for renewals: shorter than the watch waits for the answer
    /// (`WatchLinkTransport.handoff`, 10 s). One that ends later still reaches the watch, as any change of a sign-in does.
    static let limit: Duration = .seconds(7)

    static func usable(_ stored: StoredAccount) -> Bool {
        stored.resolvedEngine == .hermes && stored.ssh == nil && stored.access == nil
    }

    /// The cookies the watch gets: none without an access cookie among them (the rest opens nothing).
    static func cookies(of stored: StoredAccount) -> [WatchCookie] {
        guard usable(stored), !stored.isNous else { return [] }
        let short = (stored.cookies ?? []).filter { WatchCookie.mayLeaveIPhone($0.name) }.map {
            WatchCookie(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path, expires: $0.expires, secure: $0.secure)
        }
        return short.contains(where: \.isAccess) ? short : []
    }

    /// The Nous access token the watch gets, and when it stops working.
    static func bearer(of stored: StoredAccount) -> (token: String, expiresAt: Double)? {
        guard usable(stored), let nous = stored.nous else { return nil }
        return (nous.accessToken, nous.expiresAt)
    }

    /// Signed in here, but what the watch would get has run out. A password sign-in is never renewed before that: the
    /// gateway renews only a request without a working access cookie, and some sign-ins allow each renewal once.
    static func ranOut(_ stored: StoredAccount, now: Date = Date()) -> Bool {
        guard usable(stored), stored.hasSession else { return false }
        if stored.isNous { return stored.nous?.needsRenewal(now: now.timeIntervalSince1970) == true }
        return !cookies(of: stored).contains { $0.isAccess && !$0.expired(now: now) }
    }

    /// Any request renews a sign-in that has run out. Refused, the sign-in has ended, as on every other request.
    static func renew(_ stored: StoredAccount, vault: AccountVault = .app) async {
        let probe = AccountProbe(stored: stored, vault: vault)
        _ = try? await probe.json("GET", "/api/auth/me", query: [], body: nil, timeout: 15)
        probe.close()
        await vault.flush()
    }
}
