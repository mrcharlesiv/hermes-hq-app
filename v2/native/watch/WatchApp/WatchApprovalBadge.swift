import SwiftUI

/// Distinct from unread replies. Opening the bot still uses the existing review and confirmation flow.
struct WatchApprovalBadge: View {
    let count: Int
    var body: some View {
        Label("\(count)", systemImage: "hand.raised.fill")
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(.orange, in: Capsule())
            .foregroundStyle(.black)
            .accessibilityLabel("\(count) waiting for you")
            .accessibilityIdentifier("watch.bot.approval")
    }
}
