import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct FailedThreadRemovalTests {
    @Test func removingLocalFailureReturnsTextAndNotifiesItsParent() async throws {
        let h = try ChatHarness(stored: "demo-parent")
        let parent = h.make()
        let vault = AccountVault(service: "hq.tests.failed-thread.\(UUID())", signedOutKey: UUID().uuidString)
        defer { vault.removeAll() }
        let signIn = SignInService(store: AccountStore(vault: vault))
        signIn.debugClientFactory = { _ in parent.client }
        let model = AppModel(signIn: signIn)
        model.activate(parent.account)
        defer { model.signOut() }
        let client = try #require(parent.client as? FakeGatewayClient)
        client.onCall { method, _ in
            if method == "session.create" { throw RPCError(code: 4001, message: "invalid_params", data: nil) }
            return [:]
        }
        let store = model.threadStore
        let other = try ChatHarness(stored: "demo-other").make()
        let bot = Bot(id: "default", name: "Otto", role: nil, preview: nil, lastActive: nil,
                      isWorking: false, unread: false, pinned: false, pinOrder: nil, sectionName: nil,
                      hidden: false, canonicalSessionId: "demo-parent", head: nil)
        let key = try #require(store.start(text: "Keep the blue kite", in: parent, bot: bot, anchor: nil))
        // A refused create remains a local failure, not a stored session to delete.
        try #require(await waitUntil {
            store.threads(profile: "default", parentIds: ["demo-parent"], isBotChat: false).first?.problem != nil
        })
        let failed = try #require(store.threads(profile: "default", parentIds: ["demo-parent"], isBotChat: false).first)
        #expect(failed.storedId == nil && failed.problem != nil)
        #expect(store.removeFailed(key, in: other) == nil)
        // Let the start notification drain before watching removal.
        try await Task.sleep(for: .milliseconds(50))
        let owner = NSObject()
        var changes = 0
        store.observe(profile: "default", owner: owner) { changes += 1 }
        #expect(store.removeFailed(key, in: parent) == "Keep the blue kite")
        #expect(store.threads(profile: "default", parentIds: ["demo-parent"], isBotChat: false).isEmpty)
        #expect(await waitUntil { changes == 1 })
        #expect(store.removeFailed(key, in: parent) == nil)
    }
}
