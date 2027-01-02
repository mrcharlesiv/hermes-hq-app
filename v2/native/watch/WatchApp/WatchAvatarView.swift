import SwiftUI
import WatchKit

/// The bot's image; the initial is only a fallback while there is no image.
struct WatchAvatarView: View {
    let bot: WatchBot?
    let name: String
    var size: CGFloat

    var body: some View {
        Group {
            switch bot?.avatar {
            case .asset(let asset):
                Image(asset).resizable().scaledToFill()
            case .remote(let url):
                WatchRemoteAvatar(url: url) { initial }
            case nil:
                initial
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityLabel(name)
    }

    private var initial: some View {
        Text(bot?.initial ?? String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
            .frame(width: size, height: size)
            .background(Color.accentColor.opacity(0.3))
    }
}
