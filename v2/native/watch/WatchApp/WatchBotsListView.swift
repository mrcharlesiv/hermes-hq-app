import SwiftUI
import WatchKit

/// The Settings element's picture: a round gear on a dark glassy disc, the portraits' size and place (the carousel's last
/// element, `WatchCarousel.settingsID`). No photo, no badge.
struct WatchSettingsIcon: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(white: 0.34), Color(white: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom),
                                  lineWidth: max(1, size / 70))
            Image(systemName: "gearshape.fill")
                .font(.system(size: size * 0.5, weight: .regular))
                .foregroundStyle(LinearGradient(colors: [.white, Color(white: 0.7)], startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.35), radius: size / 40, y: size / 60)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The small pin by a pinned bot's name (list and carousel): 8 pt, the accent colour, never cut and never in the badge's
/// corner; the name gives way to it.
struct WatchPinMark: View {
    var body: some View {
        Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(.tint)
            .fixedSize().layoutPriority(1)
            .accessibilityHidden(true)
            .accessibilityIdentifier("watch.bot.pin")
    }
}

/// The bots as a plain scrolling list (Settings › Bots View › List): the Digital Crown scrolls it, nothing grows or
/// shrinks. Each bot is a small framed tile: portrait on the left, name in semibold and under it the start of its last
/// message in grey (one or two lines, cut; none when the iPhone sent none), the unread badge at the portrait. A tap
/// opens its chat. The last tile is a low Settings tile. The gateway's name and the clock are the bots screen's header; the
/// keyboard and microphone buttons are not here (writing and dictating are in the chat).
struct WatchBotsListView: View {
    let bots: [WatchBot]
    /// Group By (Settings, else the iPhone's): Sections puts small headers over the blocks, None is one list.
    var groupBy: WatchGroupBy = .none
    /// The bot whose chat is open or opening: its tile's portrait stays out while the chat shows.
    let hiddenID: String?
    var focus: FocusState<Bool>.Binding
    /// The scroll view's identity: a new one gets the crown back after a chat (`WatchCrownKeeper`).
    var identity = 0
    @Binding var position: ScrollPosition
    @Binding var offset: CGFloat
    let open: (WatchBot) -> Void
    let settings: () -> Void
    let moving: (Bool) -> Void

    static var portrait: CGFloat { WKInterfaceDevice.current().screenBounds.width < 180 ? 30 : 32 }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(WatchBotGroups.blocks(bots, groupBy: groupBy)) { block in
                    if let title = block.title {
                        // As a system List section header on watchOS: small, grey, no case change, left aligned.
                        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 8).padding(.top, 6).padding(.bottom, 1)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("watch.list.header")
                    }
                    ForEach(block.bots) { bot in
                        Button { open(bot) } label: { WatchBotTile(bot: bot, portrait: Self.portrait) }
                            .buttonStyle(WatchTileStyle())
                            .id(bot.id)
                            .accessibilityLabel(bot.spokenLabel)
                            .accessibilityIdentifier("watch.bot.\(bot.id)")
                    }
                }
                Button(action: settings) {
                    HStack(spacing: 6) {
                        Image(systemName: "gearshape.fill").font(.system(size: 13)).foregroundStyle(.secondary)
                        Text("Settings").font(.footnote.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                }
                .buttonStyle(WatchTileStyle())
                .id(WatchCarousel.settingsID)
                .accessibilityLabel("Settings")
                .accessibilityIdentifier("watch.list.settings")
            }
            .scrollTargetLayout()
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: Bool.self) { $0.contentInsets.top > 0 } action: { _, ready in
            // The navigation bar contributes its inset just after mount. Restoring sooner can shift a tile by a header.
            if ready, offset > 0 {
                position.scrollTo(y: offset)
                // Release the one-shot point: a preview changing height can replay it without the header inset.
                let request = position
                Task { @MainActor in
                    await Task.yield()
                    if position == request { position = ScrollPosition(idType: String.self) }
                }
            }
        }
        .id(identity)
        .focused(focus)
        .contentMargins(.horizontal, 2, for: .scrollContent)
        .onScrollPhaseChange { old, phase, context in
            moving(phase != .idle)
            // Tiles and section headers have different heights. Keep the actual resting place across remounts.
            guard phase == .idle, old != .idle else { return }
            let g = context.geometry
            offset = max(0, g.contentOffset.y + g.contentInsets.top)
        }
        #if DEBUG
        .onDisappear { WatchFocusLog.note("bots list disappeared") }
        .onAppear {
            WatchFocusLog.note("bots list appeared")
            // -WatchListScroll bottom: the list's end (the Settings tile).
            let arguments = ProcessInfo.processInfo.arguments
            guard let flag = arguments.firstIndex(of: "-WatchListScroll"), arguments.indices.contains(flag + 1), arguments[flag + 1] == "bottom" else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                position.scrollTo(edge: .bottom)
            }
        }
        #endif
    }
}

/// A system-row look: a dark rounded tile that dims while pressed.
private struct WatchTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: configuration.isPressed ? 0.26 : 0.17)))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct WatchBotTile: View {
    let bot: WatchBot
    let portrait: CGFloat

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            WatchAvatarView(bot: bot, name: bot.name, size: portrait)
                .overlay(alignment: .bottomTrailing) {
                    if bot.pendingApprovals > 0 {
                        WatchApprovalBadge(count: bot.pendingApprovals).offset(x: 4, y: 4)
                    } else if bot.unread > 0 {
                        Text("\(bot.unread)").font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                            .background(Capsule().fill(WatchPalette.strong))
                            .overlay(Capsule().strokeBorder(Color(white: 0.17), lineWidth: 1.5))
                            .offset(x: 4, y: 4)
                            .accessibilityLabel("\(bot.unread) unread")
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text(bot.name).font(.footnote.weight(.semibold)).lineLimit(1)
                    if bot.attention { Circle().fill(.orange).frame(width: 7, height: 7).accessibilityLabel("Waiting for your answer") }
                    if bot.showsPin { WatchPinMark() }
                }
                // All Gateways Together: where the bot lives, small under its name.
                if let gateway = bot.gatewayName {
                    Text(gateway).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
                        .accessibilityIdentifier("watch.bot.gateway")
                }
                if let preview = bot.preview, !preview.isEmpty {
                    Text(preview).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                        .accessibilityIdentifier("watch.bot.preview")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}
