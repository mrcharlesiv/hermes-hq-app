import SwiftUI
import WatchKit
import CryptoKit

/// Immutable display snapshot with an optional exact owner-bound native grant.
struct WatchRequestPresentation: Identifiable {
    let id = UUID()
    let message: WatchMessage
    let owner: WatchOpenTarget
    let digest: String
    let context: String
    let native: WatchNativeAskGrant?
    var generation: Int? { message.askGeneration }
    var incarnation: String? { message.askIncarnation }

    init(message: WatchMessage, owner: WatchOpenTarget, context: String? = nil, native: WatchNativeAskGrant? = nil) {
        self.native = native
        self.context = context ?? owner.profile
        self.message = message
        self.owner = owner
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        digest = SHA256.hash(data: (try? encoder.encode(message)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }

    struct CardKey: Hashable {
        let owner: [String?]
        let message: String
        let incarnation: String?
        let digest: String
    }
    var cardKey: CardKey {
        CardKey(owner: [owner.gateway, owner.ownerBinding, owner.profile, owner.session],
                message: message.id, incarnation: incarnation, digest: digest)
    }

    func matches(_ messages: [WatchMessage], owner: WatchOpenTarget) -> Bool {
        self.owner == owner && messages.contains(message)
    }
}

/// A missing press snapshot (including an accessibility release without press) cannot select a newer card.
struct WatchRequestTouch {
    private var snapshot: WatchRequestPresentation?
    private var consumed = false
    mutating func press(_ target: WatchRequestPresentation) { snapshot = target; consumed = false }
    mutating func activate(current: WatchRequestPresentation, renderedRevision: Int? = nil,
                           currentRevision: Int? = nil) -> WatchRequestPresentation? {
        defer { snapshot = nil; consumed = true }
        guard !consumed else { return nil }
        if let snapshot { return snapshot.cardKey == current.cardKey ? snapshot : nil }
        guard let renderedRevision, renderedRevision == currentRevision else { return nil }
        return current // immutable rendered value, never a lookup of a replacement card
    }
}

/// Capture on the native button's press, without taking finger scrolling from the ScrollView.
private struct WatchRequestPressStyle: ButtonStyle {
    let pressed: () -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
            .onChange(of: configuration.isPressed) { _, down in if down { pressed() } }
    }
}

struct WatchRequestReviewCard: View {
    let message: WatchMessage
    let owner: WatchOpenTarget
    let context: String
    var native: WatchNativeAskGrant? = nil
    var revision: Int = 0
    var currentRevision: () -> Int = { 0 }
    let open: (WatchRequestPresentation) -> Void
    @State private var touch = WatchRequestTouch()
    @State private var retry = false

    var body: some View {
        let rendered = WatchRequestPresentation(message: message, owner: owner, context: context, native: native)
        Button {
            guard let target = touch.activate(current: rendered, renderedRevision: revision, currentRevision: currentRevision()) else {
                retry = true
                return
            }
            open(target)
        } label: {
            // A card is the request's own words, and nothing else: a question's, or an approval's with its command.
            if message.approval {
                WatchApprovalCardFace(message: message, chevron: true)
            } else {
                WatchQuestionCardFace(message: message, chevron: true)
            }
        }
        .buttonStyle(WatchRequestPressStyle {
            touch.press(WatchRequestPresentation(message: message, owner: owner, context: context, native: native))
        })
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 18))
        .modifier(WatchQuestionCardSpeech(message: message))
        .accessibilityIdentifier(message.approval ? "watch.approval.card" : "watch.question.card")
        .alert(WatchApprovalWords.tapAgain, isPresented: $retry) {
            Button(WatchApprovalWords.ok, role: .cancel) {}
        } message: { Text(WatchApprovalWords.changed) }
    }
}

extension WatchPalette {
    /// The app's accent (the `.tint`), for drawing where the tint doesn't reach (a Canvas).
    static let accent = Color(red: 107 / 255, green: 176 / 255, blue: 1)
}

/// Inline Questions off: a compact card (icon, "Question", the question's first line, a chevron). Tapping it opens
/// the question sheet. Once answered it shows the question and the answer, and no longer opens anything.
struct WatchQuestionCard: View {
    let message: WatchMessage
    let open: () -> Void

    var body: some View {
        if let answer = message.question?.answer { answered(answer) } else { pending }
    }

    private var pending: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble.fill").font(.body).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Question").font(.footnote.bold()).lineLimit(1)
                    Text(message.questionSummary).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityLabel("Question: \(message.questionSummary)")
        .accessibilityHint("Opens the question")
        .accessibilityIdentifier("watch.question.card")
    }

    private func answered(_ answer: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.bubble.fill").font(.body).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(message.questionSummary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Text(answer).font(.footnote).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Question: \(message.questionSummary). Answered: \(answer)")
        .accessibilityIdentifier("watch.question.answered")
    }
}

/// The question full screen: its words, then the answers as framed boxes, scrolled with the crown; no chat bar. A tap
/// sends that answer at once and the frame breaks apart with a haptic (a short cross-fade with Reduce Motion); then
/// the sheet closes and the chat's card shows the answer. Another tap meanwhile does nothing. Closing the sheet
/// without an answer leaves the question waiting.
struct WatchQuestionSheet: View {
    let message: WatchMessage
    let answer: (String) -> Bool
    let close: () -> Void
    @State private var phase: WatchAnswerPhase
    @State private var burst: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(message: WatchMessage, answer: @escaping (String) -> Bool, close: @escaping () -> Void) {
        self.message = message
        self.answer = answer
        self.close = close
        _phase = State(initialValue: WatchAnswerPhase(message.question))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Question", systemImage: "questionmark.bubble.fill")
                        .font(.footnote.bold()).foregroundStyle(.tint)
                    Text(message.text).font(.footnote).fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 2)
                    let options = message.question?.options ?? []
                    // An answer in the person's own words shows as a frame too, once chosen.
                    let shown = options + (phase.chosen.flatMap { options.contains($0) ? nil : [$0] } ?? [])
                    ForEach(Array(shown.enumerated()), id: \.element) { index, option in
                        WatchAnswerFrame(text: option, burst: phase.chosen == option ? burst : nil,
                                         chosen: phase.chosen == option, dimmed: phase.chosen.map { $0 != option } ?? false) {
                            choose(option)
                        }
                        .accessibilityIdentifier("watch.question.option.\(index)")
                    }
                    if phase == .pending, message.question?.allowsCustom == true {
                        WatchCustomAnswerFrame(submit: choose)
                    }
                    Text("Demo question · nothing is sent").font(.caption2).foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 6)
            }
            // Even margins on both sides (the sheet's own insets are uneven, see the approval sheet).
            .contentMargins(.horizontal, 10, for: .scrollContent)
            .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
        }
        .onChange(of: message.question?.answer) { _, answer in
            // Answered elsewhere while the sheet was up: nothing left to ask here.
            let next = phase.resolved(answer)
            if next != phase { phase = next; close() }
        }
    }

    private func choose(_ option: String) {
        let next = phase.choosing(option)
        guard next != phase, answer(option) else { return }
        WKInterfaceDevice.current().play(.success)
        withAnimation(.easeOut(duration: 0.2)) { phase = next }
        burst = .now
        Task {
            try? await Task.sleep(for: WatchShatter.hold(reduceMotion: reduceMotion))
            phase = phase.settled()
            close()
        }
    }
}

/// An answer to pick: a plain framed box (thin outline, small corners, text on the left, wrapping, small type), not a
/// system watch button, so long answers fit. At least 32 pt tall, the whole box is the target.
struct WatchAnswerFrame: View {
    let text: String
    /// When this frame started breaking apart (it was chosen); nil otherwise.
    var burst: Date? = nil
    /// This answer was chosen.
    var chosen = false
    /// Another answer was chosen: this one steps back.
    var dimmed = false
    let choose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let radius: CGFloat = 8

    var body: some View {
        Button(action: choose) {
            Text(text).font(.caption)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .contentShape(RoundedRectangle(cornerRadius: Self.radius))
        }
        .buttonStyle(WatchAnswerFrameStyle(broken: chosen, fade: reduceMotion ? 0.25 : 0.05))
        .foregroundStyle(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.white))
        .overlay {
            if let burst, !reduceMotion { WatchShatter(start: burst, cornerRadius: Self.radius) }
        }
        .opacity(dimmed ? 0.35 : 1)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The frame's outline and faint fill; a press lights the fill. Once chosen the outline is gone (the pieces of
/// `WatchShatter` take its place, or it fades out with Reduce Motion).
struct WatchAnswerFrameStyle: ButtonStyle {
    var broken: Bool
    var fade: Double

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: WatchAnswerFrame.radius)
        configuration.label
            .background(shape.fill(.white.opacity(configuration.isPressed ? 0.2 : 0.07)).opacity(broken ? 0 : 1))
            .overlay(shape.strokeBorder(.white.opacity(0.4), lineWidth: 1).opacity(broken ? 0 : 1))
            .animation(.easeOut(duration: fade), value: broken)
    }
}

/// The chosen frame breaking into small pieces: its outline flashes bright for an instant, splits into short bits
/// along its edge, and the bits fly outward, spin and fade (`duration`, about 0.6 s). Drawn in a Canvas a little
/// larger than the frame, so the pieces may leave it; nothing to tap.
struct WatchShatter: View {
    let start: Date
    var cornerRadius: CGFloat = 8

    static let duration = 0.8
    /// How far past the frame the pieces may fly.
    static let spread: CGFloat = 28

    /// How long a chosen answer stays on screen before what comes next (the sheet closes, the answer line).
    static func hold(reduceMotion: Bool) -> Duration { reduceMotion ? .milliseconds(350) : .milliseconds(900) }

    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSince(start) / Self.duration
            Canvas { context, size in
                Self.draw(in: &context, size: size, t: t, radius: cornerRadius)
            }
        }
        .padding(-Self.spread)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func draw(in context: inout GraphicsContext, size: CGSize, t: Double, radius: CGFloat) {
        guard t >= 0, t < 1 else { return }
        let frame = CGRect(origin: .zero, size: size).insetBy(dx: spread, dy: spread)
        guard frame.width > 0, frame.height > 0 else { return }
        // The flash: the whole outline lights up as it breaks, with a soft glow.
        if t < 0.3 {
            let flash = 1 - t / 0.3
            let outline = Path(roundedRect: frame, cornerRadius: radius)
            var glow = context
            glow.addFilter(.blur(radius: 4))
            glow.stroke(outline, with: .color(WatchPalette.accent.opacity(flash)), lineWidth: 6)
            context.stroke(outline, with: .color(.white.opacity(flash)), lineWidth: 1.5 + 1.5 * flash)
        }
        let perimeter = 2 * (frame.width + frame.height)
        let count = min(160, max(40, Int(perimeter / 3)))
        let travel = 1 - pow(1 - t, 2.2)          // fast at first, slowing down
        let fade = pow(1 - t, 1.3)
        for index in 0..<count {
            let r1 = noise(index, 1), r2 = noise(index, 2), r3 = noise(index, 3), r4 = noise(index, 4)
            let (origin, tangent) = point(on: frame, radius: radius, at: (Double(index) + r1 * 0.7) / Double(count))
            let normal = CGVector(dx: tangent.dy, dy: -tangent.dx)      // outward (the edge is walked clockwise)
            let out = 8 + 26 * r2
            let side = (r3 - 0.5) * 16
            let x = origin.x + (normal.dx * out + tangent.dx * side) * travel
            let y = origin.y + (normal.dy * out + tangent.dy * side) * travel + 10 * t * t   // a little gravity
            let length = (3.5 + 4 * r4) * (1 - 0.4 * t)
            var piece = context
            piece.translateBy(x: x, y: y)
            piece.rotate(by: .radians(atan2(tangent.dy, tangent.dx) + (r3 - 0.5) * 7 * t))
            let color = index % 3 == 0 ? Color.white : WatchPalette.accent
            piece.fill(Path(CGRect(x: -length / 2, y: -1, width: length, height: 2)),
                       with: .color(color.opacity(min(1, fade * (0.85 + 0.35 * r1)))))
        }
    }

    /// A point on the rounded rectangle's edge at `fraction` of the way round (clockwise from the top-left), with the
    /// direction of travel there.
    static func point(on rect: CGRect, radius: CGFloat, at fraction: Double) -> (CGPoint, CGVector) {
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        let w = rect.width - 2 * r, h = rect.height - 2 * r, arc = Double.pi * r / 2
        let lengths: [Double] = [w, arc, h, arc, w, arc, h, arc]
        var d = (fraction - fraction.rounded(.down)) * lengths.reduce(0, +)
        for (index, length) in lengths.enumerated() {
            guard d > length, index < 7 else {
                let f = length > 0 ? min(1, d / length) : 0
                switch index {
                case 0: return (CGPoint(x: rect.minX + r + w * f, y: rect.minY), CGVector(dx: 1, dy: 0))
                case 2: return (CGPoint(x: rect.maxX, y: rect.minY + r + h * f), CGVector(dx: 0, dy: 1))
                case 4: return (CGPoint(x: rect.maxX - r - w * f, y: rect.maxY), CGVector(dx: -1, dy: 0))
                case 6: return (CGPoint(x: rect.minX, y: rect.maxY - r - h * f), CGVector(dx: 0, dy: -1))
                default:
                    let corner = index / 2      // 0 top-right, 1 bottom-right, 2 bottom-left, 3 top-left
                    let centre = [CGPoint(x: rect.maxX - r, y: rect.minY + r), CGPoint(x: rect.maxX - r, y: rect.maxY - r),
                                  CGPoint(x: rect.minX + r, y: rect.maxY - r), CGPoint(x: rect.minX + r, y: rect.minY + r)][corner]
                    let angle = -Double.pi / 2 + Double(corner) * Double.pi / 2 + f * Double.pi / 2
                    return (CGPoint(x: centre.x + r * cos(angle), y: centre.y + r * sin(angle)),
                            CGVector(dx: -sin(angle), dy: cos(angle)))
                }
            }
            d -= length
        }
        return (rect.origin, CGVector(dx: 1, dy: 0))
    }

    /// A fixed pseudo-random number in 0..<1 for a piece, so every frame draws the same pieces.
    static func noise(_ index: Int, _ salt: Int) -> Double {
        var x = UInt64(truncatingIfNeeded: index &* 73_856_093 ^ salt &* 19_349_663) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x % 10_000) / 10_000
    }
}

extension View {
    /// The question sheet (Inline Questions off). Up while the presentation says so and the chat has a question; it
    /// shows the chat's newest question, so it keeps showing it while the chosen answer animates after it was sent.
    func watchQuestionSheet(_ presentation: Binding<WatchChatPresentation>, question: WatchMessage?,
                            answer: @escaping (String) -> Bool) -> some View {
        sheet(isPresented: Binding(
            get: { presentation.wrappedValue == .questionSheet && question != nil && question?.askID == nil },
            set: { if !$0 && presentation.wrappedValue == .questionSheet { presentation.wrappedValue = .none } }
        )) {
            if let question {
                WatchQuestionSheet(message: question, answer: answer) {
                    if presentation.wrappedValue == .questionSheet { presentation.wrappedValue = .none }
                }
            }
        }
    }
}
