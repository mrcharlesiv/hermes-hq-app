import Foundation
import Testing
@testable import HermesHQNative

@MainActor struct ChatPromptsOwnershipTests {
    @Test func secondaryChatNeverProbesOrAnswersFocusedGateway() async throws {
        let a = PromptFakeClient(accountId: "gateway-a"), b = PromptFakeClient(accountId: "gateway-b")
        let ca = ServerRequestCenter(client: a, enabled: true), cb = ServerRequestCenter(client: b, enabled: true)
        defer { ca.shutdown(); cb.shutdown() }
        let chat = LiveChatSession(client: b, account: b.account, profile: "default", storedSessionId: "stored", title: "Demo",
                                   head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        chat.runtimeSessionId = "runtime"
        let fixture = ApprovalReceiptProvenanceTests()
        fixture.deliver(ca)
        chat.attachPrompts(cb)
        fixture.deliver(cb)
        chat.attachPrompts(ca) // AppModel focus is A: it cannot replace B's authority.
        #expect(chat.promptLink?.center === cb)
        chat.promptsCameOnScreen()
        try await chat.answerApproval("srq-live", .once)
        #expect(a.answers.isEmpty)
        #expect(a.calls("approval.pending").isEmpty && a.calls("session.events.since").isEmpty)
        #expect(b.answers.map(\.id) == ["srq-live"])
        #expect(ca.prompts(for: ["runtime"]).approvals.count == 1)
    }

    @Test func legacyWrongLinkFailsClosedEvenWithIdenticalStrings() async {
        let a = PromptFakeClient(accountId: "gateway-a"), b = PromptFakeClient(accountId: "gateway-b")
        let ca = ServerRequestCenter(client: a, enabled: true)
        defer { ca.shutdown() }
        let chat = LiveChatSession(client: b, account: b.account, profile: "default", storedSessionId: "stored", title: "Demo",
                                   head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        chat.runtimeSessionId = "runtime"
        ApprovalReceiptProvenanceTests().deliver(ca)
        // Simulate a pre-fix link to prove the answer/probe guards, independently of attach's guard.
        let link = PromptChatLink(center: ca)
        link.bind(runtime: "runtime", profile: "default", profileParam: "default", storedId: "stored")
        chat.promptLink = link
        chat.promptsCameOnScreen()
        await #expect(throws: PromptAnswerError.self) { try await chat.answerApproval("srq-live", .once) }
        #expect(a.answers.isEmpty && a.calls.isEmpty)
        #expect(ca.prompts(for: ["runtime"]).approvals.count == 1)
    }
}
