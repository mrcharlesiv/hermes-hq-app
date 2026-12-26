import SwiftUI

/// A discrete screen state, never a scroll offset. Settings, List and every chat transition have no input layer.
enum WatchCarouselInput {
    static func target(bots: [WatchBot], centered: String?, view: WatchBotsView,
                       entry: WatchChatEntry, pathIsEmpty: Bool, settled: Bool) -> WatchBot? {
        guard view == .carousel, entry == .list, pathIsEmpty, settled,
              let centered, centered != WatchCarousel.settingsID else { return nil }
        return bots.first { $0.id == centered }
    }

    /// Keep the last settled target while away: crossing rows must not rebind the input links per frame.
    struct State: Equatable {
        private(set) var botID: String?
        private(set) var away = true

        mutating func update(restingID: String?) {
            away = restingID == nil || restingID == WatchCarousel.settingsID
            if let restingID, restingID != WatchCarousel.settingsID { botID = restingID }
        }

        func offset(keyboard: Bool) -> CGFloat { away ? (keyboard ? -170 : 170) : 0 }
        func opacity(reduceMotion: Bool) -> Double { reduceMotion && away ? 0 : 1 }
    }

    static let writeID = "watch.carousel.write"
    static let dictateID = "watch.carousel.dictate"
}

/// Motion keeps this carousel-owned row mounted offscreen; chat entry removes it.
/// Equatable stops unrelated root/store updates from rebuilding a presented system TextFieldLink.
struct WatchCarouselInputView: View, Equatable {
    let bot: WatchBot
    let source: WatchDictationSource
    var state = WatchCarouselInput.State()
    var reduceMotion = false
    let presenting: () -> Void
    let submit: (WatchBot, WatchChatLaunch) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bot.id == rhs.bot.id && lhs.source == rhs.source && lhs.state == rhs.state
            && lhs.reduceMotion == rhs.reduceMotion
    }

    var body: some View {
        let _ = WatchPerf.count(.carouselInputBody)
        GeometryReader { proxy in
            HStack(spacing: WatchBarMetrics.gap) {
                inputLink(keyboard: true)
                    .offset(x: state.offset(keyboard: true))
                Color.clear.frame(width: WatchCornerIcon.side, height: WatchCornerIcon.side)
                    .allowsHitTesting(false).accessibilityHidden(true)
                Group {
                    if source == .device {
                        inputLink(keyboard: false)
                    } else {
                        Button(action: startDictation) { WatchCornerIcon(symbol: "mic.fill") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dictate to \(bot.name)")
                            .accessibilityIdentifier(WatchCarouselInput.dictateID)
                    }
                }
                .offset(x: state.offset(keyboard: false))
            }
            .opacity(state.opacity(reduceMotion: reduceMotion))
            .allowsHitTesting(!state.away)
            .accessibilityHidden(state.away)
            // The original rest animation, once per state edge, not once per scroll sample.
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.3, bounce: 0), value: state.away)
            .frame(height: WatchCornerIcon.side)
            // Fixed screen coordinates, matching barFrame before a chat has measured its face.
            .position(x: proxy.size.width / 2,
                      y: WatchScreen.bounds.maxY - proxy.frame(in: .global).minY
                          - WatchCornerIcon.side / 2 - WatchBarMetrics.bottomInset)
        }
        .ignoresSafeArea()
    }

    func submitText(_ text: String) { submit(bot, .send(text)) }
    func startDictation() { submit(bot, .dictate) }

    private func inputLink(keyboard: Bool) -> some View {
        TextFieldLink(prompt: Text(keyboard ? "Message" : "Dictate")) {
            WatchCornerIcon(symbol: keyboard ? "keyboard" : "mic.fill")
        } onSubmit: { text in submitText(text) }
        .buttonStyle(WatchCarouselInputLinkStyle(presenting: presenting))
        .accessibilityLabel("\(keyboard ? "Write" : "Dictate") to \(bot.name)")
        .accessibilityIdentifier(keyboard ? WatchCarouselInput.writeID : WatchCarouselInput.dictateID)
    }
}

/// Like the chat's input guard, latch the Crown handoff before the system presents (also for VoiceOver).
private struct WatchCarouselInputLinkStyle: PrimitiveButtonStyle {
    let presenting: () -> Void
    func makeBody(configuration: Configuration) -> some View {
        Button {
            presenting()
            configuration.trigger()
        } label: { configuration.label }
        .buttonStyle(.plain)
    }
}
