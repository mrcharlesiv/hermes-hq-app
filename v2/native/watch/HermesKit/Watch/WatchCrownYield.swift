import Foundation

// Who may rebuild an open chat's transcript (#1149, the finger that starts late).
//
// On the wrist the Digital Crown scrolls a chat at once and the finger does not, with the same rows on screen, and the
// scroll indicator jumps only around finger scrolling. What only a finger does: a touch can take the crown's focus away
// from the transcript. The chat's own view read that focus state, so the change built the whole chat again as the pan
// began; and once the scroll had come to rest the chat made a new scroll view to get the crown back, every row with
// it, first at its end and then at the end for good: the place being read was lost. Now the focus state lives outside
// the chat's body, and a new scroll view comes back to the row that was being read.
//
// A new scroll view is still the only way found to take the crown back from something that keeps it: asking through
// the focus state, or through a focus scope whose default is the transcript, does nothing. So it is still made when
// the crown is away at rest, whoever took it. `renewOnlyAfterYield` (off) makes none after a touch: then the crown
// stays away until the next finger pan on the transcript.

/// The single differences between today's transcript and the old one. Each is one switch, so each can be measured alone
/// (DEBUG: `-WatchChatVariant`).
nonisolated struct WatchTranscriptFeatures: Equatable, Sendable {
    /// The crown's focus state lives in a modifier of its own: a change of it does not build the chat again; and a new
    /// scroll view away from the end comes back to the row that was being read.
    var focusApart = false
    /// A new scroll view for the crown only after another screen, a sheet or the system's input was in front; never
    /// because a touch took the crown. Needs `focusApart`. Off: the crown would stay with whatever took it.
    var renewOnlyAfterYield = false

    /// The transcript as it was.
    static let standard = WatchTranscriptFeatures()
    static let light = WatchTranscriptFeatures(focusApart: true)
}

/// The crown keeper's rules, and who took the crown: a new scroll view is due only when something else was in front
/// since the transcript last held the crown.
struct WatchCrownYield: Equatable, Sendable {
    private(set) var keeper = WatchCrownKeeper()
    /// Another screen, a sheet or the system's input was in front since the transcript last held the crown. True at
    /// first: a chat comes in over the screen that held it.
    private(set) var yielded = true
    /// The crown left while the chat was in front with nothing over it: a touch (or something under it) took it.
    private(set) var lostInFront = 0
    /// It came back after such a loss, by itself or when asked.
    private(set) var returned = 0
    /// New scroll views made for the crown.
    private(set) var renewals = 0
    private var lostWhileOwning = false

    var identity: Int { keeper.identity }
    var focused: Bool { keeper.focused }
    var textInputPresented: Bool { keeper.textInputPresented }

    /// The transcript's focus changed. `owns`: the chat is in front with no sheet over it.
    mutating func focusChanged(_ focused: Bool, owns: Bool) {
        let input = keeper.textInputPresented
        keeper.focusChanged(focused)
        if focused {
            if lostWhileOwning { returned += 1 }
            lostWhileOwning = false
            yielded = false
        } else if keeper.held {
            if owns && !input && !yielded { lostInFront += 1; lostWhileOwning = true }
            else { yielded = true }
        }
    }

    /// Another screen or a sheet is in front now. A loss just before it was this, not a touch.
    mutating func gaveWay() {
        if lostWhileOwning { lostInFront -= 1 }
        yielded = true; lostWhileOwning = false
    }

    /// The system's text input is about to come up.
    mutating func presentInput() {
        if lostWhileOwning { lostInFront -= 1 }
        keeper.textInputPresented = true; yielded = true; lostWhileOwning = false
    }

    /// Its words were sent (Cancel has no callback: the focus coming back ends it).
    mutating func inputSubmitted() { keeper.textInputPresented = false }

    /// Whether a new scroll view is due: the chat should hold the crown, does not, and (`onlyAfterYield`) something
    /// else was in front. Without it the keeper's own rule: any loss. If so the identity moves on.
    mutating func renew(owns: Bool, onlyAfterYield: Bool) -> Bool {
        guard yielded || !onlyAfterYield else { return false }
        guard keeper.renewIfLost(owns: owns) else { return false }
        renewals += 1
        return true
    }
}
