import SwiftUI
import WatchKit

/// A decision button in a full-screen request (Run, Reject, More…): a full-width glass capsule, as low as the
/// system's toolbar buttons rather than the system's full-height button. The screen is tiny, so it is compact.
struct WatchSheetButton: View {
    let title: String
    /// The glass's tint; nil for plain glass.
    var tint: Color? = nil
    let action: () -> Void

    static var height: CGFloat { WKInterfaceDevice.current().screenBounds.width < 180 ? 30 : 32 }

    var body: some View {
        Button(action: action) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.white)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading).padding(.vertical, 6).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: Self.height)
                .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .glassEffect(tint.map { .regular.tint($0).interactive() } ?? .regular.interactive(), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityLabel(title)
    }
}
