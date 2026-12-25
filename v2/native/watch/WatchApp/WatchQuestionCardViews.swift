import SwiftUI

/// The lines of a question card: each question's words and, under a settled one, its answer or one plain word.
/// Drawn only from `WatchQuestionFace`, waiting or settled, so the card does not change shape when it is answered.
struct WatchQuestionLines: View {
    let face: WatchQuestionFace

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(face.lines.enumerated()), id: \.offset) { _, line in
                VStack(alignment: .leading, spacing: 2) {
                    // Its own height always: a card that grows (an answer under a question) never cuts a line short.
                    Text(line.question).font(.caption2).foregroundStyle(line.settled ? .secondary : .primary)
                        .lineLimit(line.settled ? 3 : 6).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("watch.question.card.text")
                    if let answer = line.answer {
                        Text(answer).font(.footnote).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("watch.question.card.answer")
                    } else if let status = line.status {
                        Text(status).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("watch.question.card.status")
                    }
                }
            }
        }
    }
}

/// A question card as the chat shows it. `chevron`: a tap opens its answers.
struct WatchQuestionCardFace: View {
    let message: WatchMessage
    let chevron: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "questionmark.bubble.fill").foregroundStyle(.tint).accessibilityHidden(true)
            WatchQuestionLines(face: WatchQuestionFace(message))
            Spacer(minLength: 0)
            if chevron { Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true) }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// What a waiting card says to VoiceOver: the request's own words and that a tap opens the answers or the decisions.
struct WatchQuestionCardSpeech: ViewModifier {
    let message: WatchMessage

    func body(content: Content) -> some View {
        if message.approval {
            let face = WatchApprovalFace(message)
            content.accessibilityLabel(face.accessibilityLabel).accessibilityHint(face.accessibilityHint ?? "")
        } else {
            let face = WatchQuestionFace(message)
            content.accessibilityLabel(face.accessibilityLabel).accessibilityHint(face.accessibilityHint ?? "")
        }
    }
}

/// A question that no longer waits: the same card with what became of it. Not a button.
struct WatchAskedCard: View {
    let message: WatchMessage

    var body: some View {
        WatchQuestionCardFace(message: message, chevron: false)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WatchQuestionFace(message).accessibilityLabel)
            .accessibilityIdentifier("watch.question.answered")
    }
}

/// A question after a tap: its full words and, below them, the answers. Nothing else.
///
/// A card that had no answers to give when it was tapped (the gateway had not listed the question yet) takes them
/// when it does. A screen that already shows answers never changes them under the finger.
struct WatchQuestionFlow: View {
    let store: WatchStore
    let conversation: String
    @State private var target: WatchRequestPresentation

    init(target: WatchRequestPresentation, store: WatchStore, conversation: String) {
        self.store = store
        self.conversation = conversation
        _target = State(initialValue: target)
    }

    var body: some View {
        Group {
            if let grant = target.native {
                WatchNativeRequestSheet(target: target, grant: grant, store: store) { message, next in
                    target = WatchRequestPresentation(message: message, owner: target.owner, context: target.context, native: next)
                }
                .id(grant.ask.id)
            } else {
                WatchQuestionWordsSheet(message: target.message)
            }
        }
        .task {
            while target.native == nil, !Task.isCancelled {
                if let message = WatchQuestionCards.current(of: target.message, in: store.messages(in: conversation)),
                   let grant = store.nativeAskGrant(for: message, in: conversation) {
                    target = WatchRequestPresentation(message: message, owner: target.owner, context: target.context, native: grant)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}

/// A question the watch cannot take an answer for: its words and one short sentence.
struct WatchQuestionWordsSheet: View {
    let message: WatchMessage
    /// A stored question may be listed a moment later: no sentence before that moment has passed.
    @State private var waited = false

    private var mayStillCome: Bool { message.askID?.hasPrefix(WatchQuestionCards.storedPrefix) == true && !waited }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let words = WatchQuestionFace.words(message) {
                    Text(words).font(.footnote).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("watch.request.text")
                }
                if mayStillCome {
                    ProgressView()
                } else {
                    Text(WatchQuestionFace.note(message)).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("watch.request.result")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.bottom, 12)
        }
        .accessibilityIdentifier("watch.request.words")
        .task {
            try? await Task.sleep(for: .seconds(4))
            waited = true
        }
    }
}
