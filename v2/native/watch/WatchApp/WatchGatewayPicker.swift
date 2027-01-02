import SwiftUI
import WatchKit

/// The gateway's name; with more than one gateway on the iPhone, a small arrow sits on its left and a tap opens a
/// compact list of the iPhone's gateways. Small things on a small screen: footnote text, an arrow of eight points,
/// two-line rows at most. It owns the list's sheet.
struct WatchGatewayButton: View {
    enum Style {
        /// In the clock's row (notice screens): small, dimmed, at most a quarter of the screen wide so the system keeps the time.
        case clockRow
        /// The bots list's own header: a little larger and brighter, as wide as the room it is given.
        case header
    }
    let store: WatchStore
    var style: Style = .clockRow
    /// The gateway list was closed (the bots list below takes the Digital Crown back).
    var onDismiss: () -> Void = {}
    /// Set when the screen owns the sheet's state (the bots screen's own tap strip opens it too: `WatchGatewayStrip`).
    var presented: Binding<Bool>?
    @State private var ownShowing = false
    private var showing: Binding<Bool> { presented ?? $ownShowing }

    var body: some View {
        label
            .sheet(isPresented: showing, onDismiss: onDismiss) {
                WatchGatewayList(store: store) { showing.wrappedValue = false }.crownSheet()
            }
            #if DEBUG
            .onAppear {
                if WatchDemoScreen(arguments: ProcessInfo.processInfo.arguments) == .gateways { showing.wrappedValue = true }
            }
            #endif
    }

    @ViewBuilder private var label: some View {
        if store.showsGatewaySwitcher {
            Button { showing.wrappedValue = true } label: { name(arrow: true) }
                .buttonStyle(.plain)
                // The whole item takes the tap, not only the letters: a near miss beside a short name (or under the
                // raised line) fell through to the system's tap-the-top, which scrolled the carousel to its first bot.
                .contentShape(Rectangle())
                .accessibilityLabel("\(store.environmentName), choose gateway")
                .accessibilityIdentifier("watch.environment")
        } else {
            name(arrow: false).accessibilityIdentifier("watch.environment")
        }
    }

    /// 40 pt on the 40 mm (162 pt wide), in proportion on the larger screens (about 51 pt on the 49 mm).
    private static var itemWidth: CGFloat { (WKInterfaceDevice.current().screenBounds.width * 0.25).rounded(.down) }

    /// The header's name (arrow included) is cut with an ellipsis at this width, so the system clock at the top right stays.
    private static var headerWidth: CGFloat { (WKInterfaceDevice.current().screenBounds.width * 0.45).rounded(.down) }

    /// The single header line is drawn this far above where the toolbar centres it, in the clock's own row (measured on the
    /// 49 and 40 mm simulators: the line's centre then matches the clock's).
    static let headerRaise: CGFloat = 11

    private func name(arrow: Bool) -> some View {
        // In the clock's row the clock sits between this and the gear; the system drops the time when this item is wider
        // than it leaves (measured on the 40 mm: 42 pt shows it, 44 pt hides it, whatever the text), so the whole item,
        // arrow included, stops at a quarter of the screen's width and the name is cut with an ellipsis.
        let header = style == .header
        return HStack(spacing: 3) {
            if arrow {
                Image(systemName: "chevron.up.chevron.down").font(.system(size: header ? 8 : 7, weight: .semibold))
                    .foregroundStyle(header ? Color.white.opacity(0.75) : .gray).accessibilityHidden(true)
                    .accessibilityIdentifier("watch.gateway.arrow")
            }
            Text(store.environmentName)
                .font(.system(size: header ? 14 : 12, weight: header ? .semibold : .regular))
                .foregroundStyle(Color.white.opacity(header ? 0.95 : 0.6))
                .lineLimit(1).truncationMode(.tail)
        }
        // The header's item is always as wide as its cap (v8): its tap area covers the left of the clock's row whatever
        // the name's length, so a tap there opens the gateways instead of scrolling the carousel to the top.
        .frame(minWidth: header && arrow ? Self.headerWidth : nil, maxWidth: header ? Self.headerWidth : Self.itemWidth, alignment: .leading)
        // The bar takes a toolbar item's tap only where something is drawn, so an all but invisible fill covers the
        // item's width and a few points above and below the line.
        .background { if header && arrow { Color.white.opacity(0.001).padding(.vertical, -8) } }
        .offset(y: header ? -Self.headerRaise : -10)
    }
}

/// The tap strip over the bots screen's header (v9). The toolbar takes an item's tap only inside the item's own frame, which
/// lies about 11 pt below the line the header draws (`WatchGatewayButton.headerRaise`), and a tap elsewhere in the bar is the
/// system's tap-the-top (it scrolls the carousel up). This strip is the screen's own view, above the bar: the whole left of
/// the clock's row, `height` tall, opens the same list. It draws nothing.
struct WatchGatewayStrip: View {
    @Binding var presented: Bool

    /// Tall enough for a finger (the line is 17 pt); the carousel's portrait starts below it.
    static let height: CGFloat = 46
    /// The left share of the screen, up to where the system clock starts (about 70 % of the width).
    static var width: CGFloat { (WKInterfaceDevice.current().screenBounds.width * 0.55).rounded(.down) }

    var body: some View {
        Button { presented = true } label: {
            Color.clear.frame(width: Self.width, height: Self.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
        .accessibilityIdentifier("watch.environment.strip")
    }
}

/// The gateway's name in the clock's row (top leading), for the screens that have no bots list.
private struct WatchGatewaySwitcher: ViewModifier {
    let store: WatchStore
    /// A notice screen names its gateway only when there is a list to open from it.
    let namesAlways: Bool
    let shown: Bool
    let onDismiss: () -> Void

    func body(content: Content) -> some View {
        content
            .toolbar {
                if shown && (namesAlways || store.showsGatewaySwitcher) {
                    ToolbarItem(placement: .topBarLeading) { WatchGatewayButton(store: store, onDismiss: onDismiss) }
                }
            }
    }
}

extension View {
    /// The gateway's name beside the clock, and the list of gateways behind it when there is more than one.
    func watchGatewaySwitcher(_ store: WatchStore, namesAlways: Bool = true, shown: Bool = true, onDismiss: @escaping () -> Void = {}) -> some View {
        modifier(WatchGatewaySwitcher(store: store, namesAlways: namesAlways, shown: shown, onDismiss: onDismiss))
    }
}

/// The iPhone's gateways: the one in use ticked, one the watch can't use (SSH on the iPhone) grey, a tailnet address
/// with a small "iPhone nearby" (only a hint: nothing is checked).
private struct WatchGatewayList: View {
    let store: WatchStore
    let close: () -> Void

    var body: some View {
        NavigationStack {
            List(store.gatewayRows) { row in
                Button {
                    store.pickGatewayRow(row.id)
                    close()
                } label: {
                    HStack(spacing: 4) {
                        if row.id == WatchAllGateways.rowID {
                            Image(systemName: "square.stack.3d.up").font(.system(size: 11)).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.name).font(.footnote).lineLimit(1)
                            if let note = row.note {
                                Text(note).font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if row.selected {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .disabled(!row.enabled)
                .accessibilityAddTraits(row.selected ? .isSelected : [])
                .accessibilityIdentifier("watch.gateway.\(row.id)")
            }
            .environment(\.defaultMinListRowHeight, 30)
            .navigationTitle("Gateways")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
