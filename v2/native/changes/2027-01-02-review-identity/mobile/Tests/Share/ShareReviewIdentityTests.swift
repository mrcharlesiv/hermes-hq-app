import Foundation
import Testing
@testable import HermesHQNative

@MainActor
struct ShareReviewIdentityTests {
    @Test func literalHandlesCannotImpersonateAnotherProfileOnEitherService() throws {
        for openClaw in [false, true] {
            let bots = [("ivy", "Ivy"), ("wren", "ivy"), ("otto", "Ivy @ivy"), ("juno", "Ivy [@ivy]")].map { profile, name in
                ShareSamples.bot(profile, name: name, session: openClaw ? "agent:\(profile):main" : profile + "_main")
            }
            var roster = ShareSamples.roster(bots: bots)
            roster.chats = ["ivy": [ShareChat(id: "notes", title: "Notes")]]
            let rows = ShareDestination.directory(roster, openClaw: openClaw)
            #expect(rows.count == (openClaw ? 4 : 5))
            #expect(Set(rows.filter(\.main).map { $0.owner.lowercased() }).count == 4)
            #expect(Set(rows.map { $0.label.lowercased() }).count == rows.count)
            let owners = ["ivy": "Ivy [@ivy] #2", "wren": "ivy @wren", "otto": "Ivy @ivy [@otto]", "juno": "Ivy [@ivy]"]
            for bot in bots {
                let main = try #require(rows.first { $0.bot == bot })
                #expect(main.main)
                #expect(main.owner == owners[bot.profile])
                #expect(rows.filter { $0.bot.profile == bot.profile }.allSatisfy { $0.owner == main.owner })
            }
        }
    }

    @Test func separatorsInDifferentFieldsCannotProduceTheSameAction() {
        var roster = ShareSamples.roster(bots: [ShareSamples.bot(), ShareSamples.bot("wren", name: "Ivy · Launch")])
        roster.chats = [
            "ivy": [ShareChat(id: "item", title: "Launch · Notes")],
            "wren": [ShareChat(id: "item", title: "Notes")]
        ]
        let rows = ShareDestination.directory(roster)
        let matches = ShareDestination.matching(rows, query: "launch notes")
        #expect(Set(matches.map(\.id)) == ["ivy:item", "wren:item"])
        #expect(Set(matches.map(\.label)).count == 2)
        for row in matches { #expect(row.title.contains("@" + row.bot.profile)) }
    }

    @Test func generatedAndTypedSuffixesStayDistinctThroughSearchRetryAndReassignment() async throws {
        let gateway = ShareStubGateway()
        var roster = gateway.roster()
        roster.chats = ["ivy": [
            ShareChat(id: "plan-123456", title: "Planning", pinned: true),
            ShareChat(id: "team-789123", title: "planning"),
            ShareChat(id: "other-246810", title: "PLANNING · 123456"),
            ShareChat(id: "typed", title: "Planning · 123456 [plan-123456]")
        ]]
        let stored = try JSONDecoder().decode(ShareRoster.self, from: JSONEncoder().encode(roster))
        let directory = ShareDestination.directory(stored)
        let matches = ShareDestination.matching(directory, query: "PLANNING @ivy")
        #expect(matches.count == 4)
        #expect(Set(matches.map { $0.label.lowercased() }).count == 4)
        let first = try #require(matches.first)
        let other = try #require(matches.first { $0.id == "ivy:other-246810" })
        #expect(first.id == "ivy:plan-123456" && first.pinned)
        #expect(first.title.contains("plan-123456"))
        #expect(other.title.contains("other-246810"))

        var recipient = ShareRecipient()
        _ = recipient.choose(first)
        #expect(recipient.actionLabel == "Send to " + first.label)
        gateway.onHTTP { $0.path == "/api/auth/me" ? .status(429) : nil }
        let request = ShareRequest(bot: first.bot, message: "Check the plan")
        recipient.failure = await shareFailure { try await gateway.sender(gateway.keychain()).send(request, roster: stored) }
        #expect(recipient.failure == .gateway(429))
        _ = recipient.choose(first)
        #expect(recipient.actionLabel == "Try again · " + first.label)
        #expect(gateway.count("prompt.submit") == 0)

        _ = recipient.choose(other)
        #expect(recipient.failure == nil)
        #expect(recipient.actionLabel == "Send to " + other.label)
        #expect(recipient.actionLabel != "Send to " + first.label)
        let selected = try #require(recipient.selection)
        gateway.onHTTP { _ in nil }
        let next = ShareRequest(bot: selected.bot, message: "Check the plan")
        let result = try await gateway.sender(gateway.keychain()).send(next, roster: stored)
        #expect(result.session == "other-246810")
        #expect(gateway.event("session.resume")?.text == "other-246810")
        #expect(gateway.count("prompt.submit") == 1)
    }
}
