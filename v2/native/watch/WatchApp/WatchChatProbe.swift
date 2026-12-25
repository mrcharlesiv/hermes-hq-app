#if DEBUG
import SwiftUI

/// DEBUG measurement switches for the chat's scrolling (#1149). `-WatchChatVariant a,b,…`: `standard` is the transcript
/// as it was, `focusApart` and `yieldOnly` turn its single differences on over it.
@MainActor enum WatchChatProbe {
    static let variants: Set<String> = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-WatchChatVariant"), arguments.indices.contains(flag + 1) else { return [] }
        return Set(arguments[flag + 1].split(separator: ",").map(String.init))
    }()

    /// The features a DEBUG launch asks for, if it names any.
    static func features() -> WatchTranscriptFeatures? {
        let named = variants.intersection(["standard", "light", "focusApart", "yieldOnly"])
        guard !named.isEmpty else { return nil }
        var features = named.contains("light") ? WatchTranscriptFeatures.light : .standard
        if named.contains("focusApart") { features.focusApart = true }
        if named.contains("yieldOnly") { features.focusApart = true; features.renewOnlyAfterYield = true }
        return features
    }

    private static func has(_ flag: String) -> Bool { ProcessInfo.processInfo.arguments.contains(flag) }
    /// `-WatchFocusThiefAtTouch`: something takes the crown at the first sign of a finger (the scroll view's
    /// `interacting`), as a touch can on the wrist. `-WatchFocusThiefAtRest`: it takes the crown once the first scroll
    /// has come to rest, and keeps it.
    static let thiefAtTouch = has("-WatchFocusThiefAtTouch")
    static let thiefAtRest = has("-WatchFocusThiefAtRest")
    /// `-WatchFocusThiefRest <n>`: at the first rest after the n-th finger contact, not the first (to get far from
    /// the end: a flick can still coast when the next one lands).
    static let thiefRest: Int = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-WatchFocusThiefRest"), arguments.indices.contains(flag + 1) else { return 1 }
        return Int(arguments[flag + 1]) ?? 1
    }()
    /// `-WatchChatVariant …,thiefYields`: the thief counts as another screen that was in front (a sheet or a thread
    /// that did not give the crown back), so a new scroll view is due even under `yieldOnly`.
    static let thiefYields = variants.contains("thiefYields")
    private static var thiefUsed = false
    private static var contacts = 0

    /// The transcript's scroll phase changed. True when the thief comes up now.
    @discardableResult static func phaseChanged(_ phase: ScrollPhase) -> Bool {
        if phase == .interacting { contacts += 1 }
        guard !thiefUsed else { return false }
        if (thiefAtTouch && phase == .interacting) || (thiefAtRest && phase == .idle && contacts >= thiefRest) {
            thiefUsed = true
            WatchPerfMonitor.scroll("thief shown at \(phase)")
            WatchThiefBox.shared.shown = true
            return true
        }
        return false
    }
}

/// Whether the touch thief is up. Its own object, so showing it does not build the chat again: only the loss of focus does.
@MainActor @Observable final class WatchThiefBox {
    static let shared = WatchThiefBox()
    var shown = false
}

/// A tiny scroll view that takes the crown when it appears.
struct WatchTouchThief: View {
    @FocusState private var focused: Bool

    var body: some View {
        if WatchThiefBox.shared.shown {
            ScrollView { Color.clear.frame(width: 2, height: 40) }
                .frame(width: 2, height: 2)
                .focused($focused)
                .onChange(of: focused) { _, focused in
                    WatchFocusLog.set("touchThief", focused)
                    WatchPerfMonitor.scroll("focus thief=\(focused)")
                }
                .accessibilityHidden(true)
        }
    }
}
#endif
