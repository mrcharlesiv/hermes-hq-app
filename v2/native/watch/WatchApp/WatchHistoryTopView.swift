import SwiftUI
import WatchKit

/// What the very top of a chat shows above its oldest message (`WatchHistoryTop`): a spinner while a page is read, a
/// small Load earlier button, the cap's note with a Handoff button, the start of the conversation, or a failure with
/// Try Again. Small type, 30 pt touch targets.
struct WatchHistoryTopView: View {
    let status: WatchHistoryStatus
    let hasMessages: Bool
    /// The chat on the iPhone, for the Handoff button.
    let chat: WatchOpenTarget
    let loadEarlier: () -> Void
    /// Reads a chat that could not be read again.
    var retry: () -> Void = {}
    @State private var phoneTarget: WatchOpenTarget?

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .sheet(isPresented: Binding(get: { phoneTarget != nil }, set: { if !$0 { phoneTarget = nil } })) {
                WatchOnPhoneSheet(web: false, available: chat.canHandoff).crownSheet()
            }
            .userActivity(WatchOpenTarget.activityType, isActive: phoneTarget?.canHandoff == true) { activity in
                guard let target = phoneTarget else { return }
                activity.title = WatchOpenTarget.title
                activity.isEligibleForHandoff = true
                activity.addUserInfoEntries(from: target.userInfo)
                activity.requiredUserInfoKeys = Set(target.userInfo.keys)
            }
    }

    @ViewBuilder private var content: some View {
        switch WatchHistoryTop.of(status, hasMessages: hasMessages) {
        case .empty:
            Text("No messages yet")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .accessibilityIdentifier("watch.history.empty")
        case .unloaded:
            VStack(spacing: 4) {
                Text("Couldn't load this chat.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .accessibilityIdentifier("watch.history.unloaded")
                smallButton("Try Again", symbol: "arrow.clockwise", id: "watch.history.reload", action: retry)
            }
        case .spinner:
            ProgressView().accessibilityIdentifier("watch.history.loading")
        case .loadingEarlier:
            // Reaching the top swaps this in during a pan. Keep the button's 30 pt slot
            // (including a two-line caption on the small watch) rather than growing it vertically.
            HStack(spacing: 4) {
                ProgressView().controlSize(.small).frame(width: 20)
                Text("Loading earlier messages").font(.system(size: 11)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(minHeight: 30)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("watch.history.loading")
        case .loadEarlier:
            smallButton("Load earlier", symbol: "arrow.up", id: "watch.history.more", action: loadEarlier)
        case .onPhone:
            VStack(spacing: 4) {
                Text(WatchHistory.cappedNote)
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .accessibilityIdentifier("watch.history.capped")
                smallButton("Open on iPhone", symbol: "iphone", id: "watch.history.phone") { phoneTarget = chat }
            }
        case .start:
            Text("Start of the conversation")
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .frame(minHeight: 20)
                .accessibilityIdentifier("watch.history.start")
        case .failed:
            VStack(spacing: 4) {
                Text("Couldn't load earlier messages")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .accessibilityIdentifier("watch.history.error")
                smallButton("Try Again", symbol: "arrow.clockwise", id: "watch.history.retry", action: loadEarlier)
            }
        }
    }

    /// A compact capsule fitted to its words, centred: the watch's own button styles stretch to the full width.
    private func smallButton(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
                Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(Color.white.opacity(0.18)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier(id)
    }
}
