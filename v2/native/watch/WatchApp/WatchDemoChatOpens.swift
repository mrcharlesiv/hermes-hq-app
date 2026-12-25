#if DEBUG
import Foundation

/// DEBUG `-WatchDemoScreen opensLoading|opensFollowing|opensEmpty|opensFailure|opensDraft`: the live source on a made-up
/// gateway, for looking at how a bot's chat opens. `opensFollowing` and `opensDraft` name another Bot Chat after four
/// seconds, as the iPhone does when the bot moved on; `opensDraft` then hands typed words to the chat it opened.
/// `opensOutbox -WatchOutbox fail|unknown|hang|busy|question`: the bots list, for words that can't go yet. `fail`: the
/// iPhone is away for the first try; `unknown`: its first answer is lost; `hang`: it never answers; `question`: Wren
/// waits on a question. `-WatchDemoRelaunch` keeps what the last launch left in the demo's defaults.
nonisolated enum WatchDemoChatOpens {
    static let words = "Could you water the fern tonight?"
    private static let first = "demo-wren", next = "demo-wren-2"

    private static func handoff(_ session: String) -> WatchHandoff {
        WatchHandoff(current: "demo-opens", accounts: [
            WatchAccount(id: "demo-opens", label: "Demo", url: "https://demo.example.com", bearer: "demo-token",
                         bots: [WatchRosterBot(profile: "wren", name: "Wren", session: session),
                                WatchRosterBot(profile: "otto", name: "Otto", session: "demo-otto")], rosterKnown: true)
        ])
    }

    private static func page(_ rows: [String], session: String) -> Data {
        let messages = rows.enumerated().map { index, text in
            ["id": index + 1, "role": index % 2 == 0 ? "user" : "assistant", "content": text] as [String: Any]
        }
        return (try? JSONSerialization.data(withJSONObject: [
            "session_id": session, "messages": messages,
            "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": messages.count]])) ?? Data()
    }

    static var mode: String {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-WatchOutbox"), arguments.indices.contains(flag + 1) else { return "ok" }
        return arguments[flag + 1]
    }

    @MainActor private final class Relay: WatchRelay {
        private var tries = 0
        func send(_ message: WatchRelayMessage) async throws {
            tries += 1
            try await Task.sleep(for: .milliseconds(500))
            if mode == "hang" { try await Task.sleep(for: .seconds(3600)) }
            if mode == "fail", tries == 1 { throw WatchRelayError.phoneAway }
            if mode == "unknown", tries == 1 { throw WatchRelayError.unconfirmed }
        }
    }

    private static func fetch(_ screen: WatchDemoScreen) -> LiveWatchConversationSource.Fetch {
        { request in
            switch request.url?.path ?? "" {
            case "/api/auth/me": return (Data(#"{"user": "me"}"#.utf8), 200)
            case WatchAsksWire.path where screen == .opensOutbox && mode == "question":
                let asks = WatchDemoLiveAsks.question.replacingOccurrences(of: "demo-scout", with: first)
                return (Data(asks.utf8), 200)
            case "/api/sessions/demo-otto/messages":
                return (page(["Any news?", "All quiet."], session: "demo-otto"), 200)
            case "/api/sessions/\(first)/messages":
                if screen == .opensLoading { try await Task.sleep(for: .seconds(3600)) }
                if screen == .opensFailure { return (Data(), 500) }
                return (page(screen == .opensEmpty ? [] : ["Plan a quiet Saturday.", "A walk, then soup."], session: first), 200)
            case "/api/sessions/\(next)/messages":
                try await Task.sleep(for: .seconds(1))
                return (page(["Start a new list.", "New list ready."], session: next), 200)
            default: return (Data(#"{"detail": "Not Found"}"#.utf8), 404)
            }
        }
    }

    @MainActor static func store(screen: WatchDemoScreen, defaults: UserDefaults) -> WatchStore {
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .bots, defaults: defaults,
                               live: { LiveWatchConversationSource(account: $0, relay: screen == .opensOutbox ? Relay() : WatchDemoRelay(), fetch: fetch(screen)) })
        store.take(handoff(first))
        if screen == .opensFollowing || screen == .opensDraft {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                store.take(handoff(next))
            }
        }
        return store
    }
}
#endif
