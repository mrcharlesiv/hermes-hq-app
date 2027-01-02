import SwiftUI

/// The crown's state for a chat whose focus lives outside its body (`WatchTranscriptFeatures.focusApart`). The chat's
/// body reads only `identity`; the focus modifier reads `inputUp`. Nothing observed here changes when a touch takes the
/// crown or gives it back.
@MainActor @Observable final class WatchCrownBox {
    /// The scroll view's `.id`: a new value makes a new scroll view.
    private(set) var identity = 0
    /// The system's text input is up.
    private(set) var inputUp = false
    @ObservationIgnored private(set) var state = WatchCrownYield()

    func focusChanged(_ focused: Bool, owns: Bool) { state.focusChanged(focused, owns: owns); sync() }
    func gaveWay() { state.gaveWay() }
    func presentInput() { state.presentInput(); sync() }
    func inputSubmitted() { state.inputSubmitted(); sync() }
    func renew(owns: Bool, onlyAfterYield: Bool) -> Bool {
        let renewed = state.renew(owns: owns, onlyAfterYield: onlyAfterYield)
        sync()
        return renewed
    }

    private func sync() {
        if identity != state.identity { identity = state.identity }
        if inputUp != state.textInputPresented { inputUp = state.textInputPresented }
    }
}

/// Holds the transcript's crown focus in a modifier of its own. A change of the focus runs this small body, not the
/// chat's: the transcript's rows are not built again when a touch takes the crown.
struct WatchCrownFocus: ViewModifier {
    let box: WatchCrownBox
    /// The chat is in front and should hold the crown.
    let owns: Bool
    /// The bar's links say the system's text input is coming up (true) or its words were sent (false).
    let input: Bool
    /// The focus changed (the log).
    let changed: (Bool) -> Void
    /// The crown is still away after the scroll came to rest: the chat makes a new scroll view if one is due, and says
    /// whether it did.
    let recover: () -> Bool

    @FocusState private var focused: Bool

    private var needsCrown: Bool { owns && !focused && !box.inputUp && !input }

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onChange(of: focused) { _, now in
                box.focusChanged(now, owns: owns)
                changed(now)
            }
            .onChange(of: owns, initial: true) { _, owns in
                if !owns { box.gaveWay() }
            }
            .onChange(of: input) { _, up in
                if up { box.presentInput() } else { box.inputSubmitted() }
            }
            // One cancellable check: input, a sheet, the focus coming back and leaving the chat cancel it.
            .task(id: needsCrown) {
                #if DEBUG
                if WatchFocusLog.keeperOff { return }
                #endif
                guard needsCrown else { return }
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                await WatchScrollGate.shared.afterScrolling()
                guard !Task.isCancelled, needsCrown else { return }
                // A new scroll view takes the crown back when one is due. Otherwise the scroll view stays as it is and
                // only asks for it (which does nothing against something that keeps it).
                if !recover() { focused = true }
            }
    }
}

extension View {
    /// The transcript's hold on the crown. With a box the focus state lives in `WatchCrownFocus`, so a touch that takes
    /// the crown (and its return) does not build the chat again; without one it is the chat's own state, read in the
    /// chat's body (the transcript as it was).
    @ViewBuilder func watchCrownFocus(_ box: WatchCrownBox?, owns: Bool, input: Bool, here: FocusState<Bool>.Binding,
                                      recover: @escaping () -> Bool, changed: @escaping (Bool) -> Void) -> some View {
        if let box {
            modifier(WatchCrownFocus(box: box, owns: owns, input: input, changed: changed, recover: recover))
        } else {
            focused(here).onChange(of: here.wrappedValue) { _, focused in changed(focused) }
        }
    }
}
