import SwiftUI

/// Every decision is made from the immutable full prompt shown here, never from its waiting-row summary.
///
/// What it shows: the request's own words (an approval's with its command) and, below them, the answers or the
/// decisions. Nothing else. What it takes, by kind (`WatchAskReply`): a listed choice, the person's own words after
/// they read them back, several picks, or one of the decisions the gateway offers. It sends once. It closes itself
/// after an answer and after the request settled elsewhere: the card in the chat says what became of it. Closing it
/// without a choice sends nothing.
struct WatchNativeRequestSheet: View {
    let target: WatchRequestPresentation
    let grant: WatchNativeAskGrant
    let store: WatchStore
    /// The next question of the same card arrived (`WatchQuestionFlow`): this screen is shown again for it.
    var follow: ((WatchMessage, WatchNativeAskGrant) -> Void)? = nil
    @State private var authorized = false
    @State private var checked = false
    @State private var sending = false
    @State private var finished: WatchNativeAskResult?
    @State private var confirmAlways = false
    /// The person's own words, shown back before they are sent.
    @State private var draft: String?
    /// A multi-select question's picks so far.
    @State private var picks: [String] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                // The request's full words and, below them, the answers or decisions: no title, no line about where
                // it came from.
                Text(!isQuestion && grant.ask.text.isEmpty ? WatchApprovalWords.fallback : grant.ask.text)
                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("watch.request.text")
                if case .approval(let command, _, let whole) = grant.ask.kind {
                    if grant.ask.jobs == 0 {
                        // A command cut short can only be rejected here: its start is enough to know it, and the
                        // way out stays a short scroll away.
                        Text(whole ? command : WatchApprovalWords.start(of: command)).font(.system(.caption2, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("watch.request.command")
                    } else if !grant.ask.jobNames.allSatisfy(grant.ask.text.contains) {
                        // A card of jobs: their names, when the words above do not already list them.
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(grant.ask.jobNames.prefix(12).enumerated()), id: \.offset) { _, name in
                                Label(name, systemImage: "calendar.badge.clock").font(.caption2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if grant.ask.jobNames.count > 12 {
                                Text(WatchApprovalWords.more(grant.ask.jobNames.count - 12)).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("watch.request.jobs")
                    }
                    if let note = grant.ask.decisionNote {
                        Text(note).font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("watch.request.note")
                    }
                }
                let state = store.nativeAskState(grant)
                if let finished {
                    result(finished)
                } else if !checked {
                    ProgressView()
                } else if authorized && state == .pending {
                    choices.disabled(sending)
                } else {
                    line(isQuestion ? WatchQuestionWords.cantAnswer : WatchApprovalWords.cantDecide)
                }
                if sending { ProgressView().accessibilityIdentifier("watch.request.sending") }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.bottom, 12)
        }
        .accessibilityIdentifier("watch.request.native")
        #if DEBUG
        .accessibilityValue(ProcessInfo.processInfo.arguments.contains("-WatchNativeAnswers")
                            ? "Fixture watch POSTs: \(WatchDemoNativeAsks.shared.posts)" : "")
        #endif
        .onChange(of: store.nativeAskState(grant), initial: true) { old, state in
            switch state {
            case .settled:
                confirmAlways = false
                authorized = false
                checked = true
                // A request that no longer waits has its card to say what became of it: this screen just goes.
                // After this watch's own answer `finish` closes it, or brings the card's next question.
                if !sending, finished != .answered { dismiss() }
            case .pending:
                // The reading came back (the connection returned): check again and offer the answers again.
                if old != .pending, checked, !authorized, !sending, finished == nil { check() }
            case .changed, .unavailable:
                confirmAlways = false
                authorized = false
                checked = true
            }
        }
        .task { check() }
        .confirmationDialog(WatchApprovalWords.alwaysTitle, isPresented: $confirmAlways, titleVisibility: .visible) {
            Button(WatchApprovalChoice.alwaysAllow.buttonTitle, role: .destructive) { send(.decision(.alwaysAllow)) }
            Button(WatchApprovalWords.cancel, role: .cancel) {}
        } message: { Text(WatchApprovalWords.always) }
    }

    private var isQuestion: Bool { !grant.ask.isApproval }

    /// What the screen says once something was sent or could not be. An answer or a decision the gateway took, and a
    /// request that settled elsewhere, are the card's to tell: this screen goes at once (or the card's next question
    /// takes its place).
    @ViewBuilder private func result(_ result: WatchNativeAskResult) -> some View {
        switch result {
        case .answered, .settledElsewhere: ProgressView()
        case .unavailable:
            line(store.nativeAnswerUnknown(grant) ? (isQuestion ? WatchQuestionWords.unknown : WatchApprovalWords.unknown)
                 : (isQuestion ? WatchQuestionWords.cantAnswer : WatchApprovalWords.cantDecide))
        case .refused: line(isQuestion ? WatchQuestionWords.refused : WatchApprovalWords.refused)
        case .notSent:
            line(isQuestion ? WatchQuestionWords.notSent : WatchApprovalWords.notSent)
            WatchSheetButton(title: isQuestion ? WatchQuestionWords.retry : WatchApprovalWords.retry) { finished = nil; checked = false; check() }
                .accessibilityIdentifier("watch.request.retry")
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.caption2).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("watch.request.result")
    }

    @ViewBuilder private var choices: some View {
        switch grant.ask.kind {
        case .question(let options, let allowsCustom):
            if let draft {
                ownWords(draft)
            } else {
                if grant.ask.multiSelect {
                    Text(WatchQuestionWords.several).font(.caption2).foregroundStyle(.secondary)
                    ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                        WatchPickRow(title: option, picked: picks.contains(option)) { toggle(option) }
                            .accessibilityIdentifier("watch.request.pick.\(index)")
                    }
                    WatchSheetButton(title: WatchQuestionWords.send,
                                     tint: picks.isEmpty ? nil : WatchPalette.strong) { send(.picks(picks)) }
                        .disabled(picks.isEmpty).opacity(picks.isEmpty ? 0.45 : 1)
                        .accessibilityIdentifier("watch.request.picks.send")
                } else {
                    ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                        WatchSheetButton(title: option) { send(.option(option)) }
                            .accessibilityIdentifier("watch.request.choice.\(index)")
                    }
                }
                if allowsCustom {
                    WatchOwnWordsLink(title: options.isEmpty ? WatchQuestionWords.openAnswer : WatchQuestionWords.ownAnswer) { take($0) }.equatable()
                }
            }
        case .approval:
            ForEach(grant.ask.decisions, id: \.rawValue) { choice in
                WatchSheetButton(title: choice.watchTitle(command: grant.ask.isCommand), tint: tint(choice)) {
                    if choice == .alwaysAllow { confirmAlways = true } else { send(.decision(choice)) }
                }.accessibilityIdentifier("watch.request.approve.\(choice.rawValue)")
            }
        }
    }

    /// The person's own words, read back before anything is sent: dictation gets words wrong.
    @ViewBuilder private func ownWords(_ words: String) -> some View {
        Text(WatchQuestionWords.yourAnswer).font(.caption2).foregroundStyle(.secondary)
        Text(words).font(.footnote).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            .overlay(RoundedRectangle(cornerRadius: WatchAnswerFrame.radius).strokeBorder(.white.opacity(0.4), lineWidth: 1))
            .accessibilityIdentifier("watch.request.own.text")
        WatchSheetButton(title: WatchQuestionWords.send, tint: WatchPalette.strong) { send(.ownWords(words)) }
            .accessibilityIdentifier("watch.request.own.send")
        WatchOwnWordsLink(title: WatchQuestionWords.sayAgain) { take($0) }.equatable()
        WatchSheetButton(title: WatchQuestionWords.back) { draft = nil }
            .accessibilityIdentifier("watch.request.own.back")
    }

    private func tint(_ choice: WatchApprovalChoice) -> Color? {
        switch choice {
        case .runOnce: WatchPalette.strong
        case .reject: .red.opacity(0.6)
        case .allowForChat, .alwaysAllow: nil
        }
    }

    private func take(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, finished == nil, !sending else { return }
        draft = words
    }

    private func toggle(_ option: String) {
        if let index = picks.firstIndex(of: option) { picks.remove(at: index) } else { picks.append(option) }
    }

    private func check() {
        Task { @MainActor in
            authorized = await store.authorizeNativeAsk(grant)
            checked = true
            #if DEBUG
            // Screenshots of states a simulator cannot type or dictate into (`WatchDemoCardCases`).
            if authorized, draft == nil, picks.isEmpty, case .question(let options, let allowsCustom) = grant.ask.kind {
                if allowsCustom, let words = WatchDemoCardCases.draft { draft = words }
                if grant.ask.multiSelect { picks = Array(options.prefix(WatchDemoCardCases.picks)) }
            }
            #endif
        }
    }

    private func send(_ reply: WatchAskReply) {
        guard authorized, !sending, finished == nil else { return }
        sending = true
        Task { @MainActor in
            let result = await store.answerNativeAsk(grant, reply: reply)
            sending = false
            authorized = false
            finish(result)
        }
    }

    /// An answered or settled request has nothing left to show: the screen says so and goes by itself. When the card
    /// has another question, that one takes this screen's place as soon as the gateway lists it.
    private func finish(_ result: WatchNativeAskResult) {
        finished = result
        guard result == .answered || result == .settledElsewhere else { return }
        Task { @MainActor in
            if result == .answered, let follow, grant.ask.batch?.hasMore == true {
                for _ in 0..<40 {
                    if let next = store.nextNativeAsk(after: grant) { follow(next.0, next.1); return }
                    try? await Task.sleep(for: .milliseconds(200))
                    guard finished == result else { return }
                }
                // It did not come (or the watch cannot take its answer): the chat shows what waits now.
                dismiss()
                return
            }
            // The card shows the answer or the decision at once: nothing to read here.
            dismiss()
        }
    }
}

/// One choice of a multi-select question: a tap puts a check on it or takes it off. Nothing is sent by the tap.
struct WatchPickRow: View {
    let title: String
    let picked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .font(.footnote).foregroundStyle(picked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                // The text takes the row's whole remaining width as its own, so a word is never broken at its last sign.
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.white)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 6).padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: WatchSheetButton.height, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityLabel(title)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// Opens the system's text input (keyboard, dictation, scribble). Equatable, so the request screen's own updates
/// (a reading every second) never rebuild the link while the system input is up.
struct WatchOwnWordsLink: View, Equatable {
    let title: String
    let submit: (String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.title == rhs.title }

    var body: some View {
        TextFieldLink(prompt: Text(WatchQuestionWords.yourAnswer)) {
            HStack(spacing: 6) {
                Image(systemName: "mic.fill").font(.caption2)
                Text(title).font(.footnote.weight(.semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.vertical, 6).padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: WatchSheetButton.height, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        } onSubmit: { submit($0) }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("watch.request.own")
    }
}
