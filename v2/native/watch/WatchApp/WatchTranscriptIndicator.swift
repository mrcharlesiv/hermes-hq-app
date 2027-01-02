import SwiftUI
import WatchKit

/// Dimensions in points. Interpolate between the SE and Ultra tracks measured on watchOS 27.
struct WatchIndicatorTrack {
    static let width: CGFloat = 6
    let top: CGFloat
    let length: CGFloat

    init(screenHeight: CGFloat) {
        let fraction = min(1, max(0, (screenHeight - 197) / 60))
        top = 33.5 + 28 * fraction
        length = 32 + 16 * fraction
    }

    struct Thumb: Equatable {
        let start: CGFloat
        let length: CGFloat

        func displacement(from other: Self) -> CGFloat {
            max(abs(start - other.start), abs((start + length) - (other.start + other.length)))
        }
    }

    func thumb(_ sample: WatchScrollSample) -> Thumb? {
        let visible = sample.contentHeight - sample.travel
        guard sample.travel > 0, visible > 0 else { return nil }
        // During rubber-banding part of the window shows blank space. Shorten towards
        // the pinned edge; a long chat already at the minimum keeps its full dot.
        let overshoot = max(0, -(sample.y + sample.topInset), -sample.remaining)
        let size = max(Self.width, length * (visible - overshoot) / sample.contentHeight)
        return Thumb(start: (length - size) * CGFloat(sample.progress), length: size)
    }
}

/// The tracker owns this reference, but only the overlay reads its observable fields.
@Observable final class WatchIndicatorState {
    enum Phase { case hidden, scrolling, resting }
    let track: WatchIndicatorTrack
    private let threshold: CGFloat
    private(set) var thumb: WatchIndicatorTrack.Thumb?
    private(set) var phase: Phase = .hidden
    private(set) var revision = 0

    let crownOnLeft: Bool

    init(screenHeight: CGFloat, scale: CGFloat, crownOnLeft: Bool = false) {
        self.crownOnLeft = crownOnLeft
        track = WatchIndicatorTrack(screenHeight: screenHeight)
        threshold = 0.5 / scale
    }

    func show(_ sample: WatchScrollSample, resized: Bool = false) {
        guard let next = track.thumb(sample) else { hide(); return }
        if let thumb {
            let distance = next.displacement(from: thumb)
            if phase == .scrolling, resized, distance >= 1 { revision += 1 }
            if distance >= threshold { self.thumb = next }
        } else {
            thumb = next
        }
        if phase != .scrolling { phase = .scrolling }
    }

    func rest() {
        if phase == .scrolling { phase = .resting }
    }

    func finishRest() {
        if phase == .resting { phase = .hidden } // Leave the last mark in place for the fade.
    }

    func hide() {
        if thumb != nil { thumb = nil }
        if phase != .hidden { phase = .hidden }
    }
}

/// Only the path changes on a scroll. Keep its layout the full size of the track.
private struct WatchIndicatorMark: View {
    let state: WatchIndicatorState
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            if let thumb = state.thumb {
                let width = WatchIndicatorTrack.width
                let rect = CGRect(x: 0, y: thumb.start, width: width, height: thumb.length)
                Path(roundedRect: rect, cornerRadius: width / 2)
                    .fill(.white)
                    .transaction { $0.animation = nil }
                    .id(state.revision)
                    .transition(.opacity)
            }
        }
        // A reflow replaces the old mark by dissolving it, never by sliding it.
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.1), value: state.revision)
    }
}

struct WatchTranscriptIndicator: View {
    let state: WatchIndicatorState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let phase = state.phase
        Capsule().fill(.white.opacity(0.15))
            .frame(width: WatchIndicatorTrack.width, height: state.track.length)
            .overlay { WatchIndicatorMark(state: state, reduceMotion: reduceMotion) }
            .opacity(phase == .hidden ? 0 : 1)
            .animation(phase == .hidden && state.thumb != nil && !reduceMotion ? .easeInOut(duration: 0.25) : nil, value: phase)
            .padding(.top, state.track.top)
            .padding(.trailing, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .ignoresSafeArea()
            // The Crown stays on its physical side when Back and the clock mirror.
            .environment(\.layoutDirection, state.crownOnLeft ? .rightToLeft : .leftToRight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: phase) {
                guard phase == .resting else { return }
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { state.finishRest() }
            }
    }
}
