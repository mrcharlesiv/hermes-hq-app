import Foundation

// #1149: the iPhone answers a message the watch relays only after it has sent it (`AskBotIntent.send`). When that takes
// longer than the watch waits, the watch says "Not sent" although the message went, and a second try would send it again.
// Each relayed message carries an id; the iPhone keeps the ids it has seen for a while: an id that is being sent waits for
// the same outcome, one that was sent gets its outcome again, neither sends a second time. A message without an id (an older
// watch) is always sent. Pure and Foundation-only; compiled into the iPhone app, the watch app and the tests.

nonisolated struct WatchRelayLedger: Sendable {
    /// How long an outcome is kept; far longer than the watch waits for an answer.
    static let keep: TimeInterval = 300
    static let maxEntries = 64

    /// What `begin` says about an id.
    enum Start: Equatable, Sendable {
        /// Never seen: send it, then `finish` it.
        case send
        /// Being sent right now: wait for its outcome (`finish` tells it).
        case wait
        /// Sent before: this is its outcome (the iPhone's words on a failure, nil on success).
        case answered(error: String?)
    }

    /// How a send that `begin` said to send ended.
    enum Outcome: Equatable, Sendable {
        /// The gateway took it.
        case sent
        /// Nothing went out (signed out, no roster, another gateway, a failure before prompt.submit): the same id may be
        /// sent again, so it is forgotten at once.
        case failed(String)
        /// It may have gone out (prompt.submit's answer never came): kept with these words, so the same id is not sent
        /// a second time; the person checks the chat.
        case unconfirmed(String)

        var words: String? {
            switch self { case .sent: nil; case .failed(let words), .unconfirmed(let words): words }
        }
    }

    private enum Entry: Sendable { case sending(Date), done(Date, String?) }
    private var entries: [String: Entry] = [:]
    private var lapsedIDs: [String] = []
    /// How many ids it holds (tests).
    var count: Int { entries.count }

    mutating func begin(id: String?, now: Date) -> Start {
        guard let id else { return .send }
        prune(now: now)
        switch entries[id] {
        case .sending: return .wait
        case .done(_, let error): return .answered(error: error)
        case nil:
            entries[id] = .sending(now)
            return .send
        }
    }

    /// The outcome of a send that `begin` said to send.
    mutating func finish(id: String?, outcome: Outcome, now: Date) {
        guard let id else { return }
        switch outcome {
        case .sent: entries[id] = .done(now, nil)
        case .unconfirmed(let words): entries[id] = .done(now, words)
        case .failed: entries[id] = nil
        }
    }

    /// The ids whose send was still going when `keep` ran out (it was dropped from the ledger): whoever waits for one
    /// needs an answer, "unconfirmed".
    mutating func takeLapsed() -> [String] {
        defer { lapsedIDs = [] }
        return lapsedIDs
    }

    private mutating func prune(now: Date) {
        for (id, entry) in entries {
            switch entry {
            case .sending(let at) where now.timeIntervalSince(at) >= Self.keep: lapsedIDs.append(id); entries[id] = nil
            case .done(let at, _) where now.timeIntervalSince(at) >= Self.keep: entries[id] = nil
            default: break
            }
        }
        // Room for one more: the oldest outcome goes, never a send in progress (its waiters would be left without one).
        while entries.count >= Self.maxEntries {
            let oldest = entries.compactMap { id, entry -> (String, Date)? in
                if case .done(let at, _) = entry { (id, at) } else { nil }
            }.min { $0.1 < $1.1 }?.0
            guard let oldest else { break }
            entries[oldest] = nil
        }
    }
}

/// The id of a message the watch relays, made once for the message and used again when the person sends the same words
/// again after the watch couldn't tell whether they arrived: the iPhone then answers with the first send's outcome
/// instead of sending a second time (`WatchRelayLedger`). A message that arrived (or the iPhone refused) is done with.
nonisolated struct WatchRelayIDs: Sendable {
    private struct Held: Sendable { var text: String; var id: String; var at: Date }
    private var held: [String: Held] = [:]

    /// The id for `text` in `conversation`: the one held for a try that ended without an answer, else a new one.
    mutating func id(for text: String, in conversation: String, now: Date, make: () -> String = { UUID().uuidString }) -> String {
        if let kept = held[conversation], kept.text == text, now.timeIntervalSince(kept.at) < WatchRelayLedger.keep { return kept.id }
        let id = make()
        held[conversation] = Held(text: text, id: id, at: now)
        return id
    }

    /// The try ended with an answer (sent, or the iPhone's own refusal): the next message gets a new id.
    mutating func settle(in conversation: String) { held[conversation] = nil }
}
