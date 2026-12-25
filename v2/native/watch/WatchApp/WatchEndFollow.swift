import SwiftUI

/// Keeping a chat at its end while it is being placed (#1149). The end is asked for when the chat opens, again when
/// the layout changes (rows get their real heights, a reply grows), and now also when the view is resized.
///
/// Measured on the 49 mm Ultra 3 with a heavy chat restored from the cache: the messages are there on the first
/// frame, so the first real layout (2 150 → 8 519 pt) lands while the chat is still flying in and the view still
/// grows (151 → 257 pt as the bars come in). The one `scrollTo` of that layout change, made inside the flight's
/// animation, glided toward an end computed for the view as it was and stopped 304 pt short of it; nothing asked
/// again, because no height change followed (only the view's size). Over the network the page arrives after the
/// flight. Follow the end explicitly while idle, without a size-change anchor during a drag.
///
/// The ask stays open until the end is reached to the point (< 1 pt): each ask made while the view still grows lands
/// a few points short (the geometry is one frame behind), and the first sample within 4 pt used to end it there, 4 pt
/// (9 px) above where the same chat rests when it comes from the network.
struct WatchEndFollow: Equatable {
    /// How far from the end still counts as at the end for the controls (pt).
    static let reachedWithin: CGFloat = 4
    /// How far from the end the ask is over (pt).
    static let doneWithin: CGFloat = 1
    /// Asks made for a rest short of the end by less than `reachedWithin` with nothing changing, before it is accepted.
    static let trims = 2

    /// The end was asked for and is not in yet. Dropped by the person's first touch.
    private(set) var asked = false
    private var trimmed = 0
    /// A finger is on the scroll view, or it is coasting after one. The finger wins: the ask is dropped when this
    /// begins, none is taken while it lasts, and no sample calls for another scroll (#1149 scroll).
    private(set) var touching = false

    enum Step: Equatable {
        /// Nothing to do (not asked, or an animation or the next layout will bring the end).
        case wait
        /// Scroll to the end again.
        case scrollAgain
        /// The end is in with its messages: the ask is over.
        case done
    }

    static func isAtEnd(_ sample: WatchScrollSample) -> Bool { sample.remaining < reachedWithin }

    mutating func ask() { guard !touching else { return }; asked = true; trimmed = 0 }
    mutating func drop() { asked = false }
    /// The scroll view's phase says a finger is down (tracking, dragging) or the content is coasting.
    mutating func touch(_ on: Bool) { touching = on; if on { asked = false } }

    /// What the next sample of the scroll view calls for. `old` is the sample before it.
    /// - the layout or the view's size changed and the end is not reached: ask again (the end moved under the ask);
    /// - the end is reached to the point (and the chat has its messages): done;
    /// - short of it by less than 4 pt with nothing changing: ask twice more, then accept it;
    /// - an older page waiting or a scroll animation running: wait (a person's scroll never gets here, it dropped the ask).
    /// The live source assembles several arrays to answer `hasMessages`. Read them only when finishing
    /// an outstanding request, never on every frame of a pan.
    mutating func step(old: WatchScrollSample, new: WatchScrollSample, hasMessages: @autoclosure () -> Bool,
                       olderPageWaiting: Bool, animating: Bool) -> Step {
        guard asked, !touching, new.contentHeight > 0 else { return .wait }
        if new.remaining < Self.doneWithin { return hasMessages() ? finish() : .wait }
        guard !olderPageWaiting else { return .wait }
        if new.contentHeight != old.contentHeight || new.viewport != old.viewport { trimmed = 0; return .scrollAgain }
        guard !animating, new.remaining < Self.reachedWithin else { return .wait }
        trimmed += 1
        return trimmed > Self.trims ? (hasMessages() ? finish() : .wait) : .scrollAgain
    }

    private mutating func finish() -> Step { asked = false; return .done }
}
