import Foundation
import Testing
@testable import HermesHQNative

extension HQMacTests {
    @Suite("GitHub and inbox events", .serialized) @MainActor struct WorkflowSources {
        @Test func sourceChoicesRequireHostSupport() throws {
            let old = try JSONDecoder().decode(HQWorkflows.Index.self, from: Data(#"{"bots":[],"items":[]}"#.utf8))
            #expect(old.sources == nil)
            let modern = try JSONDecoder().decode(HQWorkflows.Index.self, from: Data(#"{"bots":[],"items":[],"sources":["github","gmail"]}"#.utf8))
            #expect(modern.sources == ["github", "gmail"])
        }

        @Test func changingSourceClearsMessagingAccessAndKeepsSecretsOutOfTheDefinition() throws {
            var edit = HQWorkflows.Edit(owner: "ivy", draft: .init(name: "Fruit", trigger: "slack", channel: "market",
                sender: "old", steps: [.init(botId: "otto", prompt: "List fruit", notion: true)], delivery: "reply"))
            edit.draft.selectTrigger("github", owner: "ivy")
            edit.draft.github = .init(name: "garden/fruit", id: "1234", event: "issues")
            let hook = try edit.params(secret: "fictional")
            #expect(edit.draft.external && !edit.draft.message)
            #expect(hook["secret"]?.string == "fictional")
            #expect(hook["definition"]?["secret"] == nil)
            #expect(hook["definition"]?["github"]?["event"]?.string == "issues")
            #expect(hook["definition"]?["github"]?["id"]?.string == "1234")
            #expect(edit.draft.steps.first?.notion == nil && edit.draft.delivery == "chat")
            #expect(edit.draft.sender.isEmpty && edit.draft.channel.isEmpty)
            edit.savedTrigger = "github"
            edit.savedRepo = "1234"
            #expect(edit.hasToken)
            edit.draft.github?.id = "5678"
            #expect(!edit.hasToken)
            edit.draft.selectTrigger("gmail", owner: "ivy")
            edit.draft.sender = "grower@example.org"
            let mail = try edit.params(secret: "unused")
            #expect(edit.draft.external && !edit.draft.message && !edit.draft.webhook)
            #expect(mail["secret"] == nil && mail["definition"]?["github"] == nil)
            #expect(mail["definition"]?["sender"]?.string == "grower@example.org")
            #expect(edit.draft.steps.first?.approval == true && edit.draft.steps.first?.botId == "ivy")
        }
    }
}
