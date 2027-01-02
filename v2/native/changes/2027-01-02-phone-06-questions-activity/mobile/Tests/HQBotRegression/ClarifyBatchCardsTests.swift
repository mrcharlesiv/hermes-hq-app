import Foundation
import Testing
import UIKit
@testable import HermesHQNative

/// Synthetic canonical events: one generation-bound request per question, as emitted by
/// PendingControls.register_clarify. The gateway may fold context into the first question.
@MainActor
@Suite("Clarify batch cards", .serialized)
struct ClarifyBatchCardsTests {
    static let questions = ["Use a shared project?", "Which ordering?", "Which notifications?"]
    static let context = "## Three decisions\n\nThe shared project keeps related work together. **Priority** ordering makes urgent items easy to find. Notifications can be quiet or immediate.\n\n" +
        (1...6).map { "MEDIA:/demo/layout-\($0).png" }.joined(separator: "\n")

    static func labels(_ view: UIView) -> [String] {
        let own = (view as? UILabel).flatMap(\.text).map { [$0] } ?? []
        return own + view.subviews.flatMap(labels)
    }

    @Test func contextStaysAboveTheCard() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let session = h.make()
        let center = ServerRequestCenter(client: h.client, autoStart: true, enabled: true)
        session.attachPrompts(center)
        defer { center.shutdown(); session.stopObserving() }
        #expect(await h.open())
        let chat = ChatViewController(session: session)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: chat)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        #expect(await waitUntil { chat.promptsUI != nil })
        let args: JSONValue = ["context": .string(Self.context), "questions": .array(Self.questions.map {
            ["question": .string($0), "choices": ["First", "Second"]]
        })]
        await h.emit([h.event("message.start"), h.event("tool.start", ["tool_id": "batch", "name": "clarify", "args": args])])
        // Replay the complete tool arguments plus each canonical request, not just the
        // missing-arguments fallback. One running call owns all three decisions.
        for (index, question) in Self.questions.enumerated() {
            let id = "full-\(index + 1)"
            let forwarded = index == 0 ? Self.context + "\n\n" + question : question
            await h.emit([h.event("clarify.request", ["prompt_id": .string(id), "execution_generation": 1,
                                                      "question": .string(forwarded), "choices": ["First", "Second"]])])
            #expect(await waitUntil { chat.promptsUI?.dockView?.prompt.id == id })
            let dock = try #require(chat.promptsUI?.dockView)
            #expect(!dock.draft.minimized)
            #expect(dock.prompt.questions.map(\.question) == [question])
            #expect(dock.prompt.contextInChat)
            #expect(dock.prompt.displayExplanation == nil)
            let text = Self.labels(dock).joined(separator: "\n")
            #expect(!text.contains("Three decisions"))
            #expect(!text.contains("MEDIA:"))
            #expect(!text.contains("Check the chat above"))
            #expect(text.contains(question))
            await h.emit([h.event("clarify.settled", ["prompt_id": .string(id), "execution_generation": 1])])
        }
        var input = ChatRowBuilder.Input(messages: session.messages, isRunning: true, botName: "Otto", expanded: [], now: Date(), scope: "batch")
        input.prompts = PromptRowsInput(clarifyNote: .asked(count: 1, first: Self.questions[0]), clarifyDockExpanded: true)
        let bubbles = ChatRowBuilder.build(input).compactMap { row -> String? in
            if case .bubble(let b) = row.kind, !b.mine { return b.text }; return nil
        }
        #expect(bubbles.filter { $0 == Self.context }.count == 1)
    }

    @Test func unmatchedQuestionsKeepTheirDefaultAndExplicitMinimizeSurvives() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        let spy = PromptSpyChat(center: center, runtime: "batch-runtime")
        let chat = ChatViewController(session: spy)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: chat)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        #expect(await waitUntil { chat.promptsUI != nil })
        // Missing tool arguments is a supported transport/replay case. Only the first
        // request has folded context; later bare questions have no evidence of a shared call.
        for (index, question) in Self.questions.enumerated() {
            let id = "batch-\(index)"
            let text = index == 0 ? Self.context + "\n\n" + question : question
            center.receive(GatewayEvent(type: "clarify.request", sessionId: "batch-runtime", seq: nil,
                                        payload: ["prompt_id": .string(id), "execution_generation": 1,
                                                  "question": .string(text), "choices": ["First", "Second"]]))
            #expect(await waitUntil { chat.promptsUI?.dockView?.prompt.id == id })
            let dock = try #require(chat.promptsUI?.dockView)
            #expect(dock.draft.minimized == (index > 0))
            if index == 0 {
                #expect(Self.labels(dock).joined(separator: "\n").contains("Three decisions"),
                        "Without tool arguments, the forwarded context must remain on the card")
            }
            chat.promptsUI?.dockMinimize(dock)
            #expect(dock.draft.minimized)
            chat.promptsUI?.refresh()
            #expect(chat.promptsUI?.dockView === dock)
            #expect(dock.draft.minimized, "An explicit minimize is retained")
            center.receive(GatewayEvent(type: "clarify.settled", sessionId: "batch-runtime", seq: nil,
                                        payload: ["prompt_id": .string(id), "execution_generation": 1]))
        }
    }

    @Test func onlyLaterBareQuestionsOfAKnownBatchOpen() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let session = h.make()
        let center = ServerRequestCenter(client: h.client, autoStart: true, enabled: true)
        session.attachPrompts(center)
        defer { center.shutdown(); session.stopObserving() }
        #expect(await h.open())
        let chat = ChatViewController(session: session)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: chat)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        #expect(await waitUntil { chat.promptsUI != nil })
        let args: JSONValue = ["questions": .array(Self.questions.map {
            ["question": .string($0), "choices": ["First", "Second"]]
        })]
        await h.emit([h.event("message.start"), h.event("tool.start", ["tool_id": "batch", "name": "clarify", "args": args])])
        // Replay the complete tool arguments plus each canonical request, not just the
        // missing-arguments fallback. One running call owns all three decisions.
        for (index, question) in Self.questions.enumerated() {
            let id = "full-\(index + 1)"
            let forwarded = question
            await h.emit([h.event("clarify.request", ["prompt_id": .string(id), "execution_generation": 1,
                                                      "question": .string(forwarded), "choices": ["First", "Second"]])])
            #expect(await waitUntil { chat.promptsUI?.dockView?.prompt.id == id })
            let dock = try #require(chat.promptsUI?.dockView)
            #expect(dock.draft.minimized == (index == 0))
            await h.emit([h.event("clarify.settled", ["prompt_id": .string(id), "execution_generation": 1])])
        }
    }
}
