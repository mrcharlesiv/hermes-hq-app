import Foundation
import Testing
@testable import HermesHQNative

@MainActor struct AllGatewaysApprovalOwnerTests {
    func context(_ client: PromptFakeClient) -> SecondaryGatewayContext {
        SecondaryGatewayContext(account: client.account, cacheDirectory: BotsTest.tempDirectory(), readOnlyGateway: false,
                                hasSession: true, isSleepingCloud: false, isParkedAuth: false,
                                onUpdate: {}, onAuthParked: { _ in })
    }

    @Test func secondaryHasItsOwnAuthorityAndPromotionPreservesPendingCards() async throws {
        let a = PromptFakeClient(accountId: "gateway-a"), b = PromptFakeClient(accountId: "gateway-b")
        let primary = ServerRequestCenter(client: a, enabled: true)
        let secondary = context(b)
        secondary.attachLive(client: b, active: true, occluded: false, powerSaving: false, listVisible: false)
        defer { primary.shutdown(); secondary.tearDown(shutdownClient: true) }
        let owner = try #require(secondary.serverRequests)
        #expect(owner.owns(b) && !owner.owns(a))
        let fixture = ApprovalReceiptProvenanceTests()
        fixture.deliver(primary)
        owner.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: "default", storedId: "stored")
        fixture.deliver(owner)
        #expect(owner.promptsForOwner("default").approvals.count == 1)
        #expect(owner.promptsForOwner("other").approvals.isEmpty)
        let chat = LiveChatSession(client: b, account: b.account, profile: "default", storedSessionId: "stored", title: "Demo",
                                   head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        chat.runtimeSessionId = "runtime"
        chat.attachPrompts(owner)
        chat.attachPrompts(primary)
        chat.promptsCameOnScreen()
        #expect(chat.prompts.approvals.map(\.id) == ["srq-live"])
        let promoted = try #require(secondary.detachForPromotion())
        #expect(promoted.serverRequests === owner)
        #expect(owner.owns(b), "promotion must not shut down the request authority")
        secondary.adoptDemoted(promoted, active: true, occluded: false, powerSaving: false, listVisible: false)
        #expect(secondary.serverRequests === owner)
        #expect(chat.prompts.approvals.map(\.id) == ["srq-live"])
        try await chat.answerApproval("srq-live", .deny)
        #expect(a.answers.isEmpty)
        #expect(a.calls("approval.pending").isEmpty && a.calls("session.events.since").isEmpty)
        #expect(b.answers.map(\.id) == ["srq-live"])
        #expect(primary.prompts(for: ["runtime"]).approvals.count == 1)
    }
}
