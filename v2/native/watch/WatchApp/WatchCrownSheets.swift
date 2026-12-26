import SwiftUI

/// The sheets up on the watch right now: a message's table, code or link, the bot menu, an approval, the gateways.
/// A sheet holds the Digital Crown while it is up and gives it back as it closes, so the screen under it must not make
/// a new scroll view for the crown in the meantime (`WatchCrownKeeper`).
@MainActor @Observable final class WatchCrownSheets {
    static let shared = WatchCrownSheets()
    private(set) var open = 0

    fileprivate func opened() { open += 1 }
    fileprivate func closed() { open = max(0, open - 1) }
}

extension View {
    /// Counts this sheet's content in `WatchCrownSheets` while it is up. On the sheet's outermost view, so a push
    /// inside the sheet does not count as closing it.
    func crownSheet() -> some View {
        onAppear { WatchCrownSheets.shared.opened() }
            .onDisappear { WatchCrownSheets.shared.closed() }
    }
}
