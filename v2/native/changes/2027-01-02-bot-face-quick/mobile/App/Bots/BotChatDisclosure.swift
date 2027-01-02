import SwiftUI
import UIKit

/// A temporary override for one row. Keep the user's saved Chats Under Bots mode intact.
struct BotDisclosure {
    let owner: String
    let scope: ScopedBotKey
    let expanded: Bool
    let attention: Bool
    let unread: Bool
    let toggle: () -> Void

    var action: BotAccessibilityAction {
        let state = attention ? ", needs you" : unread ? ", unread" : ""
        return .init(name: (expanded ? "Hide chats" : "Show chats") + state, run: toggle)
    }
}

struct BotFaceControl: View {
    let disclosure: BotDisclosure
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            FaceHitArea(disclosure: disclosure)
                .frame(minWidth: 44, minHeight: 44)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .rotationEffect(.degrees(disclosure.expanded ? 90 : 0))
                .foregroundStyle(disclosure.attention ? Color.hqOrange : disclosure.unread ? Color.hqTintText : Color.hqLabel2)
                .frame(width: 18, height: 18)
                .background(Color(uiColor: .systemBackground), in: Circle())
                .overlay(Circle().stroke(Color.hqStroke, lineWidth: 0.5))
                .allowsHitTesting(false)
        }
        .accessibilityHidden(true) // The row exposes the same action to VoiceOver.
    }
}

/// The collection owns the hold gesture so a snapshot update can replace the original face.
final class BotFaceButton: UIButton {
    var disclosure: BotDisclosure?
    @objc func activate() { disclosure?.toggle() }
}

private struct FaceHitArea: UIViewRepresentable {
    let disclosure: BotDisclosure
    func makeUIView(context: Context) -> BotFaceButton {
        let button = BotFaceButton(type: .custom)
        button.addTarget(button, action: #selector(BotFaceButton.activate), for: .touchUpInside)
        return button
    }
    func updateUIView(_ button: BotFaceButton, context: Context) {
        button.disclosure = disclosure
        button.accessibilityIdentifier = "bot-face-\(disclosure.owner)"
    }
}

@MainActor final class BotFaceHold: NSObject, UIGestureRecognizerDelegate {
    private(set) var target: BotDisclosure?
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard !HQMotion.reduced, !UIAccessibility.isVoiceOverRunning,
              let button = touch.view as? BotFaceButton, let value = button.disclosure else { return false }
        target = value
        return true
    }
}

nonisolated enum BotQuickReply {
    static func question(_ prompt: ClarifyPrompt, now: Date = Date()) -> ClarifyQuestion? {
        guard !prompt.isPluginOwned, prompt.hasContext, prompt.questions.count == 1,
              prompt.lockedAnswers.isEmpty, !prompt.sending,
              prompt.timing?.deadline.map({ $0 > now }) ?? true,
              let question = prompt.questions.first, !question.multiSelect,
              let choices = question.choices, (2...4).contains(choices.count),
              Set(choices.map(ClarifyText.bareChoice)).count == choices.count,
              choices.allSatisfy({ !ClarifyText.bareChoice($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 100 }) else { return nil }
        let text = ([prompt.displayExplanation ?? "", question.question] + choices).joined(separator: "\n")
        // These also need the surrounding conversation when phrased as ordinary questions.
        let review = #"(?i)://|••••|\b(password|passcode|passphrase|secrets?|tokens?|credentials?|api[-_ ]?key|verification code|otp|sudo|pin|login|sign in|approve|approval|allow|deny|authori[sz]e|grant|send|email|post|publish|share|upload|delete|deploy|execute|connect|purchase|buy|pay|payment|charge|transfer|book a|place an order)\b"#
        guard text.range(of: review, options: .regularExpression) == nil else { return nil }
        return question
    }

    static func preview(_ row: SessionSummary) -> String? {
        if let pending = row.pending { return pending.prefix + " " + pending.text }
        if row.status == .needsInput { return row.inputDetail ?? "Needs you" }
        if row.isRunning || row.status == .working { return row.step ?? "Working…" }
        return row.unread ? row.preview : nil
    }
}

/// Bound to one live, ordinary question. No approval, password or plugin request enters this path.
@MainActor struct BotInlineQuestion {
    let center: ServerRequestCenter
    let runtime: String
    let incarnation: String
    let prompt: ClarifyPrompt
    let question: ClarifyQuestion
    let current: () -> Bool

    static func find(app: AppModel, owner: ScopedBotKey, session: SessionSummary) -> Self? {
        guard owner.profile == session.profile, session.taskRoute == nil, !session.archived,
              !session.outside, !app.readOnlyGateway,
              let center = app.requestCenter(for: owner.accountId), center.connection == .ready,
              center.client.connectionState == .ready,
              !center.client.account.locallyReadOnly, !center.client.account.isOpenClaw else { return nil }
        let requests = center.allOpenPrompts().filter { $0.profile == owner.profile && $0.storedSessionId == session.id }
        guard requests.count == 1, let request = requests.first, let prompt = request.clarify,
              let question = BotQuickReply.question(prompt), let entry = center.entry(prompt.id),
              entry.state == .open, entry.unconfirmedSince == nil else { return nil }
        let incarnation = entry.incarnation
        return Self(center: center, runtime: request.sessionId, incarnation: incarnation, prompt: prompt, question: question) { [weak app, weak center] in
            guard let app, let center, !app.readOnlyGateway,
                  app.requestCenter(for: owner.accountId) === center, center.connection == .ready,
                  !center.client.account.locallyReadOnly, center.entry(prompt.id)?.incarnation == incarnation,
                  center.client.connectionState == .ready,
                  center.entry(prompt.id)?.state == .open, center.entry(prompt.id)?.unconfirmedSince == nil else { return false }
            let matches = center.allOpenPrompts().filter { $0.profile == owner.profile && $0.storedSessionId == session.id }
            guard matches.count == 1, let live = matches.first, live.sessionId == request.sessionId,
                  live.id == prompt.id, let next = live.clarify, next.draftReview == prompt.draftReview else { return false }
            return BotQuickReply.question(next) == question
        }
    }

    var draft: ClarifyDraft { ClarifyStaging.initialDraft(prompt, saved: center.draft(prompt.id)) }
    var selected: String? { draft.stages[question.qid]?.choices.first }
    func pick(_ value: String) -> Bool {
        guard current(), question.choices?.contains(value) == true else { return false }
        var draft = draft
        draft.stages[question.qid] = ClarifyStaging.toggle(question, draft.stages[question.qid] ?? ClarifyStage(), value)
        center.saveDraft(prompt.id, draft)
        return true
    }

    func send(_ choice: String) async throws -> Bool {
        guard current(), let stage = draft.stages[question.qid], stage.choices == [choice],
              let answer = ClarifyStaging.stagedAnswer(question, stage) else { return false }
        try await center.sendClarify(prompt.id, answers: [(qid: question.qid, answer: answer)])
        return true
    }
}

struct BotAnswerChoices: View {
    let request: BotInlineQuestion
    let open: () -> Void
    @State private var selected: String?
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        let choice = selected ?? request.selected
        VStack(alignment: .leading, spacing: 2) {
            if let context = request.prompt.displayExplanation {
                Text(context).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
            }
            Text(request.question.question).font(Font.hq(.subheadline, weight: .medium))
            ForEach(request.question.choices ?? [], id: \.self) { item in
                Button {
                    if request.pick(item) { selected = request.selected } else { failed = true }
                } label: {
                    Label(item, systemImage: choice == item ? "checkmark.circle.fill" : "circle")
                        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityAddTraits(choice == item ? .isSelected : [])
                .disabled(busy || failed)
            }
            if failed { Text("Check this question in chat.").foregroundStyle(Color.hqOrange) }
            HStack {
                Button("Open chat", action: open).frame(minHeight: 44)
                Spacer()
                Button("Send") {
                    guard let choice, !busy else { return }
                    busy = true
                    Task { @MainActor in
                        do { let sent = try await request.send(choice); failed = !sent }
                        catch { failed = true }
                        busy = false
                    }
                }
                .buttonStyle(.borderedProminent).disabled(choice == nil || failed || busy)
            }
        }
        .buttonStyle(.borderless)
        .font(Font.hq(.subheadline))
        .padding(.leading, BotChatsMetrics.textX).padding(.trailing, BotChatsMetrics.leading)
        .padding(.bottom, 6)
    }
}

/// Per-run local notifications. This never mutes a bot or marks a reply as read.
nonisolated struct BotTurnAlerts {
    struct Turn: Hashable, Sendable {
        let id = UUID()
        let generation: Int?
        let epoch: Int?
        let admission: String?
        var failed = false
        var quiet = false
    }
    private(set) var turns: [String: Turn] = [:]

    mutating func setQuiet(_ value: Bool, runtime: String, turn: UUID) {
        guard turns[runtime]?.id == turn else { return }
        turns[runtime]?.quiet = value
    }

    mutating func receive(_ event: GatewayEvent) -> Bool {
        let runtime = event.sessionId
        guard !runtime.isEmpty, !event.replayed else { return false }
        if event.type == "message.start" {
            if let existing = turns[runtime], existing.generation == event.generation,
               existing.epoch == event.socketEpoch, existing.admission == event.admissionId,
               existing.admission != nil || existing.generation != nil { return false }
            if turns.count >= 256 { turns.removeAll() }
            turns[runtime] = Turn(generation: event.generation, epoch: event.socketEpoch, admission: event.admissionId)
            return false
        }
        guard let turn = turns[runtime], turn.generation == event.generation,
              turn.epoch == event.socketEpoch,
              event.admissionId == nil || event.admissionId == turn.admission else { return false }
        let payload = event.payload
        let failed = payload["error"].isTruthy || payload["success"]?.bool == false ||
            payload["partial"]?.bool == true || payload["interrupted"]?.bool == true ||
            payload["unsaved"].isTruthy || payload["warning"].isTruthy || payload["persisted"]?.bool == false ||
            payload["is_error"].isTruthy || payload["failed"].isTruthy || payload["failure_reason"].isTruthy ||
            payload["question"].isTruthy || payload["requires_action"].isTruthy || payload["approval"].isTruthy
        switch event.type {
        case "tool.complete":
            if failed || ["failed", "error"].contains(payload["status"]?.string ?? "") { turns[runtime]?.failed = true }
        case "session.info" where payload["running"]?.bool == false:
            turns[runtime] = nil
        case "session.interrupt", "turn.interrupted", "error":
            turns[runtime] = nil
        case "message.complete":
            turns[runtime] = nil
            let status = payload["status"]?.string ?? ""
            return turn.quiet && !turn.failed && !failed && turn.admission == event.admissionId &&
                ["", "ok", "success", "complete", "completed"].contains(payload["outcome"]?.string ?? "") &&
                ["", "ok", "success", "complete", "completed", "done"].contains(status)
        default: break
        }
        return false
    }
}

struct BotTurnControl {
    let runtime: String
    let turn: BotTurnAlerts.Turn
    let change: (Bool) -> Void

    @MainActor static func make(_ app: AppModel, owner: ScopedBotKey, session: SessionSummary) -> Self? {
        guard app.account?.id == owner.accountId, app.connection == .ready,
              owner.profile == session.profile, session.taskRoute == nil, session.status != .needsInput,
              !session.archived, session.isRunning || session.status == .working else { return nil }
        let matches = app.runningChats.filter { $0.value.profile == owner.profile && $0.value.storedId == session.id }
        guard matches.count == 1, let runtime = matches.first?.key,
              let turn = app.botTurnAlerts.turns[runtime] else { return nil }
        return Self(runtime: runtime, turn: turn) { [weak app] quiet in
            guard let app, app.account?.id == owner.accountId, app.connection == .ready,
                  app.runningChats[runtime]?.profile == owner.profile,
                  app.runningChats[runtime]?.storedId == session.id else { return }
            app.botTurnAlerts.setQuiet(quiet, runtime: runtime, turn: turn.id)
        }
    }
}

struct BotTurnPicker: View {
    let control: BotTurnControl
    @State private var choice: Bool?

    var body: some View {
        Picker("Completion alerts on this device", selection: Binding(get: { choice ?? control.turn.quiet }, set: {
            choice = $0
            control.change($0)
        })) {
            Text("Only problems").tag(true)
            Text("When done").tag(false)
        }
        .accessibilityHint("Only problems skips normal completion sounds and alerts for this run on this device.")
        .pickerStyle(.segmented)
        .frame(minHeight: 44)
        .padding(.leading, BotChatsMetrics.textX).padding(.trailing, BotChatsMetrics.leading)
    }
}

struct BotChatLinks: View {
    let count: Int
    let botName: String
    let tint: Color
    let open: () -> Void
    let create: (() -> Void)?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { links }
            VStack(alignment: .leading, spacing: 0) { links }
        }
        .buttonStyle(.borderless)
        .font(Font.hq(.subheadline, weight: .medium))
        .padding(.leading, BotChatsMetrics.textX)
        .padding(.trailing, BotChatsMetrics.leading)
        .padding(.bottom, BotChatsMetrics.tail)
        .background(alignment: .leading) {
            BotChatsLine(last: true, tint: tint, lineX: BotChatsMetrics.lineX, style: .saved, more: true)
        }
    }

    @ViewBuilder private var links: some View {
        Button(action: open) {
            HStack(spacing: 4) {
                Text(count > 1 ? "All \(count) chats" : "All chats")
                Image(systemName: "chevron.right").font(.caption)
            }
            .frame(minHeight: 44)
        }
        .accessibilityLabel("All chats with \(botName)")
        if let create {
            Spacer(minLength: 4)
            Button(action: create) { Label("New chat", systemImage: "square.and.pencil").frame(minHeight: 44) }
                .foregroundStyle(Color.hqLabel2).accessibilityLabel("New chat with \(botName)")
        }
    }
}
