import SwiftUI
import WatchKit

/// A bot's question in the chat, shown the way Settings › Inline Questions says: a card that opens the question full
/// screen (the default), or the question with its answers right under it.
struct WatchQuestionEntry: View {
    let message: WatchMessage
    let style: WatchEntryStyle
    /// Opens the question sheet.
    let open: () -> Void
    /// Sends an answer; false when the question no longer takes one.
    let answer: (String) -> Bool
    /// The inline answers folded away: the chat's height changed.
    var settled: () -> Void = {}

    var body: some View {
        switch style {
        case .card: WatchQuestionCard(message: message, open: open)
        case .inline: WatchInlineQuestion(message: message, answer: answer, settled: settled)
        }
    }
}

/// Inline Questions on: the question in the chat with its answers right under it. A tap sends that answer; the other
/// answers fold away while the chosen frame breaks apart (haptic); then the entry shows the answer with a check.
struct WatchInlineQuestion: View {
    let message: WatchMessage
    let answer: (String) -> Bool
    var settled: () -> Void = {}
    @State private var phase: WatchAnswerPhase
    @State private var burst: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(message: WatchMessage, answer: @escaping (String) -> Bool, settled: @escaping () -> Void = {}) {
        self.message = message
        self.answer = answer
        self.settled = settled
        _phase = State(initialValue: WatchAnswerPhase(message.question))
    }

    private var options: [String] { message.question?.options ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Question", systemImage: "questionmark.bubble.fill")
                    .font(.caption2.bold()).foregroundStyle(.tint)
                Text(message.text).font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .watchChatBack(radius: 18, surface: message.question?.answer == nil ? .pendingRequest : .row)
            .padding(.trailing, 14)
            .accessibilityIdentifier("watch.question.inline")
            switch phase {
            case .pending, .answering:
                // Only the chosen one stays while it breaks apart; the others fold away.
                let chosen = phase.chosen
                let shown = chosen.map { [$0] } ?? options
                ForEach(shown, id: \.self) { option in
                    WatchAnswerFrame(text: option, burst: chosen == option ? burst : nil, chosen: chosen == option) {
                        choose(option)
                    }
                    .accessibilityIdentifier("watch.question.option.\(options.firstIndex(of: option) ?? options.count)")
                    .transition(.asymmetric(insertion: .identity,
                                            removal: .opacity.combined(with: .scale(scale: 0.9, anchor: .top))))
                }
                if chosen == nil, message.question?.allowsCustom == true {
                    WatchCustomAnswerFrame(submit: choose)
                        .transition(.asymmetric(insertion: .identity,
                                                removal: .opacity.combined(with: .scale(scale: 0.9, anchor: .top))))
                }
            case .answered(let chosen):
                WatchAnsweredLine(answer: chosen).transition(.opacity)
            }
        }
        // Clear of the bottom bar when this is the last thing in the chat.
        .padding(.bottom, 8)
        .onChange(of: message.question?.answer) { _, answer in
            withAnimation(.easeOut(duration: 0.2)) { phase = phase.resolved(answer) }
        }
    }

    private func choose(_ option: String) {
        let next = phase.choosing(option)
        guard next != phase, answer(option) else { return }
        WKInterfaceDevice.current().play(.success)
        withAnimation(.easeInOut(duration: 0.3)) { phase = next }
        burst = .now
        Task {
            try? await Task.sleep(for: WatchShatter.hold(reduceMotion: reduceMotion))
            withAnimation(.easeOut(duration: 0.25)) { phase = phase.settled() }
            try? await Task.sleep(for: .milliseconds(300))
            settled()
        }
    }
}

/// The answer picked, in place of the answers: a check and its words, in the tint, without a frame.
struct WatchAnsweredLine: View {
    let answer: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "checkmark").font(.caption2.bold())
            Text(answer).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.tint)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Answered: \(answer)")
        .accessibilityIdentifier("watch.question.answer")
    }
}

/// Own words as the answer (typed, or dictated through the system's text input): a framed box like the answers, with
/// the keyboard and microphone it opens.
struct WatchCustomAnswerFrame: View {
    let submit: (String) -> Void

    var body: some View {
        TextFieldLink(prompt: Text("Your answer")) {
            HStack(spacing: 6) {
                Image(systemName: "mic.fill").font(.caption2)
                Text("Your own answer").font(.caption)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .overlay(RoundedRectangle(cornerRadius: WatchAnswerFrame.radius)
                .strokeBorder(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
            .contentShape(RoundedRectangle(cornerRadius: WatchAnswerFrame.radius))
        } onSubmit: { text in
            submit(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Your own answer")
        .accessibilityIdentifier("watch.question.custom")
    }
}

/// Inline Approvals on: the request in the chat with three small buttons right under it: a blue check (Run), a red
/// cross (Reject) and a grey "…" that opens Allow for This Chat and Always Allow.
struct WatchInlineApproval: View {
    let message: WatchMessage
    let decide: (WatchApprovalChoice) -> Void
    let more: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                Label(WatchApprovalWords.title, systemImage: "exclamationmark.shield.fill")
                    .font(.caption2.bold()).foregroundStyle(.orange)
                Text(message.text).font(.footnote).fixedSize(horizontal: false, vertical: true)
                Text(message.command ?? "").font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(4)
                if !message.offers(.runOnce) {
                    Text(WatchApprovalWords.cutCommand).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .watchChatBack(radius: 18, surface: .pendingRequest)
            .padding(.trailing, 14)
            .accessibilityIdentifier("watch.approval.inline")
            HStack(spacing: 10) {
                if message.offers(.runOnce) {
                    WatchRoundButton(symbol: "checkmark", label: WatchApprovalChoice.runOnce.buttonTitle, tint: WatchPalette.strong) {
                        decide(.runOnce)
                    }
                    .accessibilityIdentifier("watch.approval.inline.run")
                }
                WatchRoundButton(symbol: "xmark", label: WatchApprovalChoice.reject.buttonTitle, tint: .red.opacity(0.7)) {
                    decide(.reject)
                }
                .accessibilityIdentifier("watch.approval.inline.reject")
                if message.offersMore {
                    WatchRoundButton(symbol: "ellipsis", label: WatchApprovalWords.moreTitle, tint: .gray.opacity(0.5), action: more)
                        .accessibilityIdentifier("watch.approval.inline.more")
                }
            }
            .padding(.leading, 4)
            // Clear of the bottom bar when this is the last thing in the chat.
            .padding(.bottom, 10)
        }
    }
}

/// A small round glass button with a symbol (about 32 pt): the inline decisions.
struct WatchRoundButton: View {
    let symbol: String
    let label: String
    var tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: WatchSheetButton.height * 0.44, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: WatchSheetButton.height + 4, height: WatchSheetButton.height)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .watchChatBack(tint: tint, radius: WatchSheetButton.height / 2, surface: .pendingRequest, interactive: true)
        .accessibilityLabel(label)
    }
}

/// Inline Approvals' "…": the two wider decisions on their own full screen (only those the request offers).
struct WatchApprovalMoreSheet: View {
    let decide: (WatchApprovalChoice) -> Void
    /// The request: a live one offers only Hermes's own choices and says what Always Allow does; nil is the demo's.
    var message: WatchMessage? = nil
    @State private var confirmingAlways = false

    private func offers(_ choice: WatchApprovalChoice) -> Bool { message?.offers(choice) ?? true }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Text(WatchApprovalWords.moreTitle).font(.footnote.bold()).foregroundStyle(.secondary)
                if offers(.allowForChat) {
                    WatchSheetButton(title: WatchApprovalChoice.allowForChat.buttonTitle) { decide(.allowForChat) }
                        .accessibilityIdentifier("watch.approval.more.chat")
                }
                if offers(.alwaysAllow) {
                    WatchSheetButton(title: WatchApprovalChoice.alwaysAllow.buttonTitle) { confirmingAlways = true }
                        .accessibilityIdentifier("watch.approval.more.always")
                }
            }
            .padding(.horizontal, 10)
            .frame(maxHeight: .infinity)
        }
        .confirmationDialog(WatchApprovalWords.alwaysTitle, isPresented: $confirmingAlways, titleVisibility: .visible) {
            Button(WatchApprovalChoice.alwaysAllow.buttonTitle, role: .destructive) { decide(.alwaysAllow) }
            Button(WatchApprovalWords.cancel, role: .cancel) { }
        } message: { Text(message?.askID == nil ? WatchApprovalWords.demoAlways : WatchApprovalWords.always) }
    }
}
