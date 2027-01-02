import Foundation

/// Keeps the Digital Crown on the scroll view of the screen in front: the carousel (or the bots list), a chat, a
/// thread (#1149 v8).
///
/// On watchOS a scroll view gets the crown as the screen's default focus: when it appears, or when a sheet over it
/// closes. Once something else has taken the crown (a chat opened over the carousel, a focusable view under a tap),
/// asking for it back does nothing: its `@FocusState` stays false, and `resetFocus` with `.prefersDefaultFocus`, a
/// short `.disabled` or `.scrollDisabled` do not move it either. `.focusable()` on the scroll view does take the focus,
/// but then the crown turns nothing. (All measured in the simulator with real crown events.) What works is a new
/// scroll view: a new identity appears and gets the default focus, from the thief or from nobody.
///
/// The keeper holds that identity and decides when a new one is due: the screen should hold the crown, its scroll view
/// does not, and no new one has been made since it last held it (a second one would do no better and could loop).
public struct WatchCrownKeeper: Equatable, Sendable {
    /// The scroll view's identity (`.id`): a new value makes a new scroll view.
    public private(set) var identity = 0
    /// The scroll view holds the crown now (its `@FocusState`).
    public private(set) var focused = false
    /// It has held the crown at least once: losing it since is a loss, not a screen still coming in.
    public private(set) var held = false
    /// A new scroll view was made since it last held the crown.
    public private(set) var renewed = false

    /// System input takes focus deliberately. Even a check queued before the tap must leave its presenter mounted.
    public var textInputPresented = false

    public init() {}

    /// The scroll view's focus changed.
    public mutating func focusChanged(_ focused: Bool) {
        self.focused = focused
        if focused {
            // Cancel has no TextFieldLink callback: watchOS returns focus to the transcript instead.
            textInputPresented = false
            held = true
            renewed = false
        }
    }

    /// Whether the screen needs a new scroll view to get the crown back (`owns`: it should hold it now). If so the
    /// identity moves on.
    public mutating func renewIfLost(owns: Bool) -> Bool {
        guard owns, !textInputPresented, !focused, !renewed else { return false }
        identity += 1
        renewed = true
        return true
    }

    /// Whether a chat or thread should hold the crown: its pieces are in place (not flying in or out), nothing is
    /// pushed over it (a thread) and no sheet is up (its own, a message's, the bot menu: they hold the crown while up
    /// and give it back as they close).
    public static func chatOwns(placed: Bool, covered: Bool, sheets: Int) -> Bool {
        placed && !covered && sheets == 0
    }
}
