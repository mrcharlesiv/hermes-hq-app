import SwiftUI
import WatchKit

/// The scroll target keeps a constant pitch. Only the rendered portrait and caption move inside it.
struct WatchCarouselRow: View {
    let bot: WatchBot
    let size: CGFloat
    let pitch: CGFloat
    let viewportMid: CGFloat
    let resting: Bool
    let isCentered: Bool
    let reduceMotion: Bool
    let settledDiameter: CGFloat
    let settledOffset: CGFloat
    let nameHeight: CGFloat
    let portraitHidden: Bool

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: pitch)
            .overlay {
                portrait.visualEffect { content, proxy in
                    let style = appearance(proxy)
                    return content.scaleEffect(style.scale).offset(y: style.offset).opacity(style.opacity)
                }
            }
            .overlay {
                caption.visualEffect { content, proxy in
                    let style = appearance(proxy)
                    return content.scaleEffect(style.labelScale).offset(y: style.labelOffset).opacity(style.opacity)
                }
            }
            .contentShape(Rectangle().inset(by: -max(0, (settledDiameter + nameHeight - pitch) / 2)))
            // Hit testing is decided at touch-down. Reaching idle under a finger can't turn a stop into a tap.
            .allowsHitTesting(resting && isCentered)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(bot.spokenLabel)
            .accessibilityAddTraits(.isButton)
    }

    // Both overlays start at the row centre. Their effects don't change layout or feed back into the measurement.
    nonisolated private func appearance(_ proxy: GeometryProxy) -> WatchCarousel.Appearance {
        let distance = proxy.frame(in: .named("carousel")).midY - viewportMid
        return WatchCarousel.Appearance(distance: distance, pitch: pitch, size: size, diameter: settledDiameter,
                                        settledOffset: settledOffset, nameHeight: nameHeight, reduceMotion: reduceMotion)
    }

    private var portrait: some View {
        // Draw at full resolution; scale the face and its badges together, without resizing the image.
        let diameter = settledDiameter
        return ZStack {
            Group {
                if bot.id == WatchCarousel.settingsID {
                    WatchSettingsIcon(size: diameter)
                } else {
                    WatchAvatarView(bot: bot, name: bot.name, size: diameter)
                }
            }
                .opacity(portraitHidden ? 0 : 1)
                // Gone at once: the flying copy takes over from the first frame, a fading original would show twice.
                .transaction(value: portraitHidden) { $0.animation = nil }
                .overlay {
                    // On the rim at the lower right (the gear and the gateway sit at the top right).
                    if bot.pendingApprovals > 0 {
                        WatchApprovalBadge(count: bot.pendingApprovals)
                            .offset(x: -diameter * 0.354, y: diameter * 0.354)
                    } else if bot.attention {
                        Circle().fill(.orange).frame(width: 7, height: 7)
                            .offset(x: -diameter * 0.354, y: diameter * 0.354)
                            .accessibilityLabel("Waiting for your answer")
                    }
                    if bot.unread > 0 {
                        Text("\(bot.unread)").font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .glassEffect(.regular.tint(.blue), in: .capsule)
                            .offset(x: diameter * 0.354, y: diameter * 0.354)
                            .accessibilityLabel("\(bot.unread) unread")
                    }
                }
        }
    }

    private var caption: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Text(bot.name).font(.footnote.weight(.semibold)).lineLimit(1)
                if bot.showsPin { WatchPinMark() }
            }
            if let gateway = bot.gatewayName {
                Text(gateway).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("watch.bot.gateway")
            }
        }
        .frame(height: nameHeight, alignment: .top)
        .accessibilityHidden(true)
    }
}
