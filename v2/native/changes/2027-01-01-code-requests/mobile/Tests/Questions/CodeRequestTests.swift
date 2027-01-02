import Testing
import UIKit
@testable import HermesHQNative

/// A box made for codes belongs to Hermes' own private request. Everywhere else a typed code is ordinary chat, and the
/// field has to look like it.
@MainActor
struct CodeRequestTests {
    private let ask = "Example Shop sent a 6-digit verification code to your email. Please reply with the code."

    private func fields<Field: UIView>(_ type: Field.Type, in view: UIView) -> [Field] {
        ((view as? Field).map { [$0] } ?? []) + view.subviews.flatMap { fields(type, in: $0) }
    }

    @Test func aReplyAskingForACodeAddsNoBoxToTheChat() async throws {
        let spy = SpyChatSession()
        spy.messages = [ChatMessage(id: "a", role: .assistant, parts: [.text(ask)], timestamp: Date(), rowId: 1)]
        let chat = ChatViewController(session: spy)
        chat.loadViewIfNeeded()
        spy.messages[0].revision += 1
        spy.onChange?(.updated(ids: ["a"]))
        try await Task.sleep(for: .milliseconds(400))
        #expect(chat.composer.editBanner == nil)
        #expect(chat.composer.textView.textContentType == nil)
        #expect(fields(UITextField.self, in: chat.view).allSatisfy { $0.textContentType != .oneTimeCode && !$0.isSecureTextEntry })
        chat.composer.text = "482910"
        #expect(chat.composer.text == "482910")
        #expect(chat.composer.textView.textContentType == nil)
    }

    @Test(arguments: [false, true])
    func aQuestionAskingForACodeGetsTheOrdinaryField(hasChoices: Bool) throws {
        let question = ClarifyQuestion(qid: "q0", question: ask, choices: hasChoices ? ["Send it again", "Stop"] : nil, multiSelect: false)
        let page = QuestionPageView(question: question, stage: ClarifyStage(other: hasChoices), last: true)
        let field = try #require(page.answerField)
        #expect(field.codeField == nil)
        #expect(!field.textView.isHidden)
        #expect(field.textView.textContentType == nil)
        #expect(!field.textView.isSecureTextEntry)
        #expect(fields(UITextField.self, in: page).isEmpty)
        #expect(!fields(UILabel.self, in: field).contains { $0.text == "Verification code" })
    }

    /// Light and dark, more contrast, the smallest and largest text, and a card that came back after a failed send.
    @Test func theOrdinaryFieldReadsInEveryLook() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        let prompt = ClarifyPrompt(id: "srq-look", questions: [ClarifyQuestion(qid: "q0", question: ask, choices: nil, multiSelect: false)])
        for style in [UIUserInterfaceStyle.light, .dark] {
            for contrast in [UIAccessibilityContrast.normal, .high] {
                for size in [UIContentSizeCategory.extraSmall, .accessibilityExtraExtraExtraLarge] {
                    let look = "\(style.rawValue) \(contrast.rawValue) \(size.rawValue)"
                    host.overrideUserInterfaceStyle = style
                    host.traitOverrides.accessibilityContrast = contrast
                    host.traitOverrides.preferredContentSizeCategory = size
                    let dock = QuestionDockView(prompt: prompt, draft: ClarifyDraft(page: 0, stages: ["q0": ClarifyStage(draft: "482910")]),
                                                note: "Not sent. Try again.")
                    dock.frame = host.view.bounds.insetBy(dx: 8, dy: 60)
                    host.view.addSubview(dock)
                    host.view.layoutIfNeeded()
                    let field = try #require(fields(DockTextField.self, in: dock).first)
                    #expect(field.traitCollection.userInterfaceStyle == style, "\(look)")
                    #expect(field.traitCollection.preferredContentSizeCategory == size, "\(look)")
                    #expect(field.codeField == nil && !field.textView.isHidden && !field.textView.isSecureTextEntry, "\(look)")
                    #expect(field.text == "482910", "\(look)")
                    #expect(field.isEditable, "\(look)")
                    let frame = field.convert(field.bounds, to: host.view)
                    #expect(frame.height >= 44, "\(look)")
                    #expect(frame.width >= 44 && frame.minX >= 0 && frame.maxX <= host.view.bounds.width, "\(look)")
                    let ink = try #require(field.textView.textColor), ground = try #require(field.backgroundColor)
                    #expect(reads(ink, on: ground, field.traitCollection) >= 4.5, "\(look)")
                    dock.removeFromSuperview()
                }
            }
        }
    }

    private func reads(_ ink: UIColor, on ground: UIColor, _ traits: UITraitCollection) -> Double {
        func rgba(_ color: UIColor) -> RGBA {
            var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return RGBA(unit: Double(r), Double(g), Double(b), Double(a))
        }
        let under = rgba(ground)
        return rgba(ink).over(under).contrast(with: under)
    }

    @Test func hermesOwnCodeRequestKeepsItsPrivateSheet() throws {
        let sheet = PromptSheetController(prompt: ValuePrompt(id: "srq-code", kind: .vaultCode, params: ["site": "Example Shop"]))
        sheet.loadViewIfNeeded()
        let field = try #require(fields(UITextField.self, in: sheet.view).first)
        #expect(field.textContentType == .oneTimeCode)
        field.text = "482 910"
        #expect(sheet.value == "482910")
    }

    /// The code box's update also kept this card current.
    @Test func theCardForAnAppABotWaitsForStillFollowsTheChat() throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        let live = LiveChatSession(client: client, account: client.account, profile: "default", storedSessionId: "stored", title: "Demo",
                                   head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        live.runtimeSessionId = "runtime"
        live.attachPrompts(center)
        let chat = ChatViewController(session: live)
        chat.loadViewIfNeeded()
        #expect(chat.connectionCard == nil)
        func payload(_ seq: Double, state: String) -> JSONValue {
            ["op_id": "op-1", "seq": .number(seq), "deadline_at": .number(Date().timeIntervalSince1970 + 600), "settled": .bool(state == "connected"),
             "targets": [["name": "google_calendar", "kind": "connector", "action": "connect", "state": .string(state), "display": "Google Calendar"]]]
        }
        _ = center.connections.receive("connection.request", session: "runtime", payload: payload(1, state: "pending"))
        chat.promptsDidChange()
        #expect(chat.connectionCard != nil)
        _ = center.connections.receive("connection.update", session: "runtime", payload: payload(2, state: "connected"))
        chat.promptsDidChange()
        #expect(chat.connectionCard == nil)
    }
}
