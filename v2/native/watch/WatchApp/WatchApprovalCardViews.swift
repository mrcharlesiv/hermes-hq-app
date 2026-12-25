import SwiftUI

/// The lines of an approval card: why Hermes asks, the command in monospace and, once it no longer waits, what was
/// decided or one plain word. Drawn only from `WatchApprovalFace`, waiting or decided, so the card keeps its shape.
struct WatchApprovalLines: View {
    let face: WatchApprovalFace

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Its own height always: a card that grows (an outcome under the request) never cuts a line short.
            Text(face.words).font(.caption2).foregroundStyle(face.settled ? .secondary : .primary)
                .lineLimit(face.settled ? 3 : 6).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("watch.approval.card.text")
            if let command = face.command {
                Text(command).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                    // Two lines: with three lines of words the card still fits the 40 mm screen. A tap shows it whole.
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("watch.approval.card.command")
            }
            if let outcome = face.outcome {
                Text(outcome).font(.footnote).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("watch.approval.card.outcome")
            } else if let status = face.status {
                Text(status).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("watch.approval.card.status")
            }
        }
    }
}

/// An approval card as the chat shows it: the question card's shape with a shield. `chevron`: a tap opens its decisions.
struct WatchApprovalCardFace: View {
    let message: WatchMessage
    let chevron: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.tint).accessibilityHidden(true)
            WatchApprovalLines(face: WatchApprovalFace(message))
            Spacer(minLength: 0)
            if chevron { Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true) }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// An approval whose decision is on its way, or that no longer waits: the same card with what became of it. Not a
/// button.
struct WatchDecidedCard: View {
    let message: WatchMessage

    var body: some View {
        WatchApprovalCardFace(message: message, chevron: false)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WatchApprovalFace(message).accessibilityLabel)
            .accessibilityIdentifier("watch.approval.decided")
    }
}

/// An approval after a tap: the request and, below it, its decisions. Nothing else.
///
/// A card the watch could take no decision for when it was tapped (no fresh reading yet) takes them when it can. A
/// screen that already shows decisions never changes them under the finger.
struct WatchApprovalFlow: View {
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
                WatchNativeRequestSheet(target: target, grant: grant, store: store).id(grant.ask.id)
            } else {
                WatchApprovalWordsSheet(message: target.message)
            }
        }
        .task {
            while target.native == nil, !Task.isCancelled {
                // The same request, by its id, as the chat lists it now; never another one.
                if let message = WatchApprovalCards.current(of: target.message, in: store.messages(in: conversation)),
                   let grant = store.nativeAskGrant(for: message, in: conversation) {
                    target = WatchRequestPresentation(message: message, owner: target.owner, context: target.context, native: grant)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}

/// An approval the watch cannot take a decision for: the request and one short sentence.
struct WatchApprovalWordsSheet: View {
    let message: WatchMessage

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(WatchApprovalFace(message).words).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("watch.request.text")
                if let command = WatchApprovalFace.command(message) {
                    Text(command).font(.system(.caption2, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("watch.request.command")
                }
                Text(WatchApprovalFace.note(message)).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("watch.request.result")
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.bottom, 12)
        }
        .accessibilityIdentifier("watch.request.words")
    }
}
