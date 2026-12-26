import Foundation

/// Every fixed word a person can read or hear on an approval, in one place (as `WatchQuestionWords` for a question).
/// None of them names another device.
nonisolated enum WatchApprovalWords {
    // The decisions as their buttons say them: Run and Reject for a command, Allow and Deny for anything else Hermes
    // asks leave for (a schedule, a folder, a website).
    static let run = "Run"
    static let allow = "Allow"
    static let reject = "Reject"
    static let deny = "Deny"
    static let allowForChat = "Allow for This Chat"
    static let alwaysAllow = "Always Allow…"
    /// Always Allow asks once more before anything is sent.
    static let alwaysTitle = "Always Allow This Command?"
    static let always = "Hermes will run this command from now on without asking."
    static let cancel = "Cancel"

    // What the watch must not allow: one short sentence each. Deny stays where the gateway offers it.
    /// The gateway cut the command: it was not shown whole.
    static let cutCommand = "This command is too long to show whole, so it can't be approved here."
    /// The gateway may have cut the request's own words (a job to schedule is only there).
    static let cutRequest = "This request is too long to show whole, so it can't be approved here."
    /// Allowing a card of several jobs means choosing which to save.
    static let jobs = "A request with several jobs can't be approved here."
    /// The watch has no view of the change.
    static let edit = "A change to a file can't be approved here."
    /// A kind this build does not know, or a row it could not read whole.
    static let cantApprove = "This request can't be approved here."
    /// No decision can be sent from the watch (no fresh reading, or this request was already used here).
    static let cantDecide = "This request can't be decided here."

    // What became of it. A decision is named only once the gateway confirmed it.
    static let allowedOnce = "Allowed once"
    static let allowedForChat = "Allowed for this chat"
    static let alwaysAllowed = "Always allowed"
    static let denied = "Denied"
    /// The gateway said that it was already decided (409); the watch does not know how.
    static let alreadyDecided = "Decided"
    /// It is no longer listed and nothing says what was decided (decided elsewhere, timed out, the turn stopped).
    static let noLongerWaiting = "No longer waiting"
    static let sending = "Sending…"
    /// The decision left the watch and nothing clear came back. The next reading settles it; it is never sent again
    /// by itself.
    static let unknown = "Not sure the decision arrived. Checking…"
    /// The gateway's clear no: nothing was done, and the same decision is not sent again.
    static let refused = "The decision wasn't taken, so nothing was done."
    static let notSent = "Not sent. Try again."
    static let retry = "Try again"

    /// The request's words when the gateway gives none.
    static let fallback = "Run this command?"
    /// VoiceOver: what kind of card this is, and what a tap does.
    static let title = "Approval needed"
    static let hint = "Opens the decisions"
    /// The card changed between the press and the tap.
    static let tapAgain = "Tap again"
    static let changed = "The request changed. Review it and try again."
    static let ok = "OK"

    // The watch's own demo approval (no gateway behind it) and the Inline Approvals setting.
    static let short = "Approval"
    static let opensRequest = "Opens the request"
    static let more = "More…"
    static let moreTitle = "More"
    static let demo = "Demo approval · nothing will run"
    static let demoAlways = "Demo only. No permission is saved and nothing is run."

    /// "and 3 more": job names the screen has no room for.
    static func more(_ count: Int) -> String { "and \(count) more" }

    /// The confirmed decision as the card says it.
    static func decided(_ choice: WatchApprovalChoice) -> String {
        switch choice {
        case .runOnce: allowedOnce
        case .allowForChat: allowedForChat
        case .alwaysAllow: alwaysAllowed
        case .reject: denied
        }
    }

    /// Which of the two sentences a request that is not whole gets: the plugin cuts a description at 1,000
    /// characters without a mark, so one that reaches the limit is the part that may be cut.
    static func cut(description: String) -> String {
        description.unicodeScalars.count >= WatchAsk.descriptionMax ? cutRequest : cutCommand
    }

    /// The start of a command that is not shown whole.
    static func start(of command: String, limit: Int = 300) -> String {
        command.count > limit ? String(command.prefix(limit)) + "…" : command
    }

    /// Every fixed word of an approval, for the test that reads them all.
    static let all: [String] = [
        run, allow, reject, deny, allowForChat, alwaysAllow, alwaysTitle, always, cancel,
        cutCommand, cutRequest, jobs, edit, cantApprove, cantDecide,
        allowedOnce, allowedForChat, alwaysAllowed, denied, alreadyDecided, noLongerWaiting, sending, unknown, refused,
        notSent, retry, fallback, title, hint, tapAgain, changed, ok, more(2),
        short, opensRequest, more, moreTitle, demo, demoAlways,
    ] + WatchApprovalChoice.allCases.map(\.buttonTitle)
}

/// What an approval's card shows in the chat and after a tap. The views draw only from this, so a test can walk every
/// state and read every word.
nonisolated struct WatchApprovalFace: Equatable, Sendable {
    /// Why Hermes asks (the gateway's own words for the request).
    var words: String
    /// The command's start, drawn in monospace; nil when the request names none.
    var command: String?
    /// What was decided, once the gateway confirmed it.
    var outcome: String?
    /// One plain word or sentence while nothing is confirmed ("Sending…", "No longer waiting").
    var status: String?
    /// A tap opens the decisions.
    var opens: Bool

    /// How much of a command the card in the chat shows; the screen after a tap shows all of a whole one.
    static let cardCommand = 160

    init(_ message: WatchMessage) {
        words = message.text.isEmpty ? WatchApprovalWords.fallback : message.text
        let command = (message.command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.command = command.isEmpty ? nil : WatchApprovalWords.start(of: command, limit: Self.cardCommand)
        outcome = message.decided?.answer
        status = message.decided?.status
        // With a decision on its way, of unknown fate or known, there is nothing left to choose.
        opens = message.approval && message.askID != nil && message.decided == nil
    }

    var settled: Bool { outcome != nil || status != nil }

    var accessibilityLabel: String {
        [WatchApprovalWords.title, words, command, outcome ?? status].compactMap { $0 }.joined(separator: ". ")
    }
    var accessibilityHint: String? { opens ? WatchApprovalWords.hint : nil }

    /// The command as the screen after a tap shows it: all of a whole one, the start of one the gateway cut.
    static func command(_ message: WatchMessage) -> String? {
        guard let command = message.command, !command.isEmpty else { return nil }
        return message.askCommandComplete == false ? WatchApprovalWords.start(of: command) : command
    }

    /// The one sentence shown in place of the decisions when the watch cannot take one. That a request is not whole
    /// is said first.
    static func note(_ message: WatchMessage) -> String {
        if let note = message.askNote { return note }
        if message.askCommandComplete == false { return WatchApprovalWords.cut(description: message.text) }
        return WatchApprovalWords.cantDecide
    }

    /// Everything a person can meet on this card: for the test that reads it all.
    var everyWord: [String] {
        [words, command, outcome, status, accessibilityLabel, accessibilityHint].compactMap { $0 }
    }
}

/// One card per approval the gateway lists, with what this watch knows became of it (`WatchAskOutcome`). An outcome
/// belongs to the request with its id and to no other: two requests for the same command are two cards.
nonisolated enum WatchApprovalCards {
    struct Result: Equatable, Sendable {
        /// The chat's messages with every approval that no longer waits in its place in time.
        var messages: [WatchMessage]
        /// The approvals the gateway lists, each followed by those decided after it that stood below it; drawn last.
        var waiting: [WatchMessage]
    }

    /// - Parameters:
    ///   - messages: the chat as it is drawn without approvals, oldest first.
    ///   - live: the listed approvals as the source projects them (`askID`, incarnation).
    ///   - outcomes: what this watch knows of approvals it showed.
    static func project(messages: [WatchMessage], live: [WatchMessage], outcomes: [WatchAskOutcome]) -> Result {
        let outcomes = outcomes.filter(\.approval)
        let listed = Set(live.compactMap(\.askID))
        let waiting = live.map { message -> WatchMessage in
            guard let outcome = outcomes.first(where: { $0.id == message.askID }) else { return message }
            var card = message
            card.decided = outcome.item
            return card
        }
        var messages = messages
        var tail = waiting
        let ahead = Dictionary(outcomes.map { ("ask-" + $0.id, Set($0.after)) }, uniquingKeysWith: { first, _ in first })
        for outcome in outcomes where !listed.contains(outcome.id) {
            // Not a request any more: no `askID`, nothing to tap, and never taken for one that waits (`approval`).
            let card = WatchMessage(id: "ask-" + outcome.id, isUser: false, text: outcome.question, command: outcome.command,
                                    decided: outcome.item)
            var at = place(of: outcome, in: messages)
            // Its place is the end of the chat and a request that was listed before it still waits there: it stays
            // below that request's card, so no card changes places when one of several is decided.
            let before = Set(outcome.after)
            if messages[at...].allSatisfy({ $0.decided != nil }), tail.contains(where: { $0.askID.map(before.contains) == true }),
               let last = tail.lastIndex(where: { before.contains(String($0.id.dropFirst("ask-".count))) }) {
                tail.insert(card, at: last + 1)
                continue
            }
            // Among cards that stand in the same place: in the order the requests were listed.
            while at < messages.count, messages[at].decided != nil, ahead[messages[at].id]?.contains(outcome.id) != true { at += 1 }
            messages.insert(card, at: at)
        }
        return Result(messages: messages, waiting: tail)
    }

    /// Where the card of an approval that no longer waits stands: where it stood when the watch noted it. After the
    /// message it followed; when that message has become a stored row since (the person's own words, the bot's words
    /// as they arrived), after the newer row with the same words; else after the last row the watch had then.
    private static func place(of outcome: WatchAskOutcome, in messages: [WatchMessage]) -> Int {
        if let anchor = outcome.anchor, let at = messages.lastIndex(where: { $0.id == anchor }) { return at + 1 }
        func row(_ message: WatchMessage) -> Int? { WatchHistory.row(message.id) }
        if let words = outcome.anchorWords, !words.isEmpty,
           let at = messages.lastIndex(where: { message in
               guard message.decided == nil, message.text.trimmingCharacters(in: .whitespacesAndNewlines) == words else { return false }
               guard let newest = outcome.newest else { return true }
               return (row(message) ?? .max) > newest
           }) {
            return at + 1
        }
        if let newest = outcome.newest, let at = messages.lastIndex(where: { (row($0) ?? .max) <= newest }) { return at + 1 }
        return messages.count
    }

    /// The waiting card of the same request as `message`, as the chat shows it now.
    static func current(of message: WatchMessage, in messages: [WatchMessage]) -> WatchMessage? {
        guard message.approval, let id = message.askID else { return nil }
        return messages.first { $0.approval && $0.askID == id && $0.decided == nil }
    }
}
