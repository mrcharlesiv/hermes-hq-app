import SwiftUI
import WatchKit

/// Full screen in place of the bots list when there is no gateway the watch can use, or it didn't answer. Not a
/// sheet and no title. Its one button (Try Again) sits in the bottom toolbar, in the space the rounded corners leave.
/// If symbol, title and sentence don't fit above it (a long sentence on the smallest watch), the symbol goes first;
/// only a large text size falls back to a scrolling column.
struct OptionalGatewaySwitcher: ViewModifier {
    let store: WatchStore?
    @ViewBuilder func body(content: Content) -> some View {
        if let store { content.watchGatewaySwitcher(store, namesAlways: false) } else { content }
    }
}

struct WatchNoticeView: View {
    let notice: WatchNotice
    var retryPhase: WatchRetryPhase = .idle
    /// With more than one gateway, a notice still names its gateway and lets the person pick another.
    var store: WatchStore? = nil
    var act: () -> Void = {}

    var body: some View {
        NavigationStack {
            ViewThatFits(in: .vertical) {
                content(showsSymbol: true)
                content(showsSymbol: false)
                ScrollView { content(showsSymbol: true) }
            }
            .modifier(OptionalGatewaySwitcher(store: store))
            .toolbar {
                if let action = notice.action {
                    ToolbarItem(placement: .bottomBar) {
                        Button(action: act) {
                            if retryPhase == .trying { ProgressView() } else { Text(action.title) }
                        }
                        .buttonStyle(.glass)
                        .disabled(retryPhase == .trying)
                        .accessibilityLabel(action.title)
                        .accessibilityIdentifier("watch.notice.action")
                    }
                }
            }
        }
    }

    private func content(showsSymbol: Bool) -> some View {
        VStack(spacing: 4) {
            if showsSymbol {
                Image(systemName: notice.symbol).font(.title3).foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            Text(notice.title).font(.headline).multilineTextAlignment(.center)
                .accessibilityIdentifier("watch.notice.title")
            Text(notice.message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .accessibilityIdentifier("watch.notice.message")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
    }
}
