import Foundation
import Testing
@testable import HermesHQNative

private func helperBot(_ phrase: String = "3 helpers working") -> Bot {
    var bot = Bot(id: "ivy", name: "Ivy", role: nil, preview: "Done", lastActive: nil, isWorking: false,
                  unread: true, pinned: false, pinOrder: nil, sectionName: nil, hidden: false,
                  canonicalSessionId: "c", head: nil)
    bot.helpersRunning = true
    bot.step = phrase
    return bot
}

extension BotStoreTests {
    @Test @MainActor func backgroundProcessClaimsAnimateAndClearTheCanonicalBot() async throws {
        let client = BotsFakeGatewayClient()
        client.on("profiles.list") { _ in BotsTest.profilesResult([BotsTest.row("ivy", canonical: BotsTest.session("c", preview: "Done", lastActive: 1))]) }
        let bots = BotStore(client: client, account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: .fast, autoStart: true)
        defer { bots.stop() }
        #expect(await BotsTest.waitUntil { bots.phase == .full })
        let activity = ActivityStore(client: client, frameMode: .manual)
        activity.onLiveWorkChange = { profile in
            bots.setHelperChats(profile, activity.liveWorkStoredIds(profile: profile))
        }
        activity.setProcessClaims(runtimeId: "runtime", profile: "ivy", storedId: "c", [ProcessClaim(id: "process", running: true)])
        bots.setSteps(["ivy": ["c": activity.liveWorkSteps().first!.phrase]])
        var bot = try #require(bots.bot(named: "ivy"))
        #expect(!bot.isWorking && bot.helpersRunning)
        #expect(BotList.secondLine(bot).text == "1 background task…")
        #expect(BotList.rowBadge(bot) == .working)
        #expect(BotList.showsArc(bot, ring: true))
        activity.setProcessClaims(runtimeId: "runtime", profile: "ivy", storedId: "c", [])
        bots.setSteps([:])
        bot = try #require(bots.bot(named: "ivy"))
        #expect(!bot.helpersRunning)
        #expect(BotList.rowBadge(bot) == nil)
        #expect(!BotList.showsArc(bot, ring: true))
        #expect(BotList.secondLine(bot).text == "Done")
    }
}

extension BotListTests {
    @Test(arguments: ["3 helpers working", "2 background tasks", "1 helper working · 1 background task"])
    func helpersAndProcessesShareTheTurnAnimation(_ phrase: String) {
        var bot = helperBot(phrase)
        #expect(!bot.isWorking)
        #expect(BotList.rowStatus(bot) == .helpers)
        #expect(BotList.secondLine(bot).text == phrase + "…")
        #expect(BotList.animatesWork(bot))
        #expect(BotList.rowBadge(bot) == .working)
        #expect(BotList.showsArc(bot, ring: true))
        #expect(!BotList.showsUnread(bot))
        bot.helpersRunning = false
        bot.step = nil
        #expect(BotList.rowStatus(bot) == .idle)
        #expect(BotList.secondLine(bot).text == "Done")
        #expect(!BotList.animatesWork(bot))
        #expect(BotList.rowBadge(bot) == nil)
        #expect(!BotList.showsArc(bot, ring: true))
        #expect(BotList.showsUnread(bot))
    }
}

extension WorkingRingTests {
    @Test func helpersRespectTheRingSwitchAndWaitingCue() {
        var bot = helperBot()
        #expect(BotList.showsArc(bot, ring: true))
        #expect(!BotList.showsArc(bot, ring: false))
        #expect(BotList.rowBadge(bot) == .working)
        bot.needsInput = .approval
        #expect(!BotList.showsArc(bot, ring: true))
        #expect(BotList.rowStatus(bot) == .needsInput)
    }
}

extension PresenceRulesTests {
    @Test func helperBadgeKeepsTheSamePresencePriorityAsATurn() {
        var bot = helperBot()
        bot.presence = BotPresence(usingComputer: true)
        #expect(BotList.rowBadge(bot) == .computer)
        bot.presence = BotPresence(browserLine: "Using its browser")
        #expect(BotList.rowBadge(bot) == .working)
        bot.presence = nil
        #expect(BotList.rowBadge(bot) == .working)
    }
}

extension BotsListTests {
    @Test func helperAnimationAlsoWinsOverAStandingTileProblem() {
        var bot = helperBot()
        bot.attention = "Try again"
        #expect(BotList.tileShowsWorkingOverProblem(bot, status: .attention, ringOn: false))
        #expect(!BotList.tileShowsWorkingOverProblem(bot, status: .attention, ringOn: true))
        bot.helpersRunning = false
        #expect(!BotList.tileShowsWorkingOverProblem(bot, status: .attention, ringOn: false))
    }
}

extension RosterRulesTests {
    @Test func helperAndBackgroundWordsRemainHonest() {
        for phrase in ["3 helpers working", "2 background tasks"] {
            let line = RosterRules.secondLine(isWorking: false, step: phrase, helpersRunning: true, preview: RosterPreview.botPreview(text: "Done", fromBot: nil, role: nil))
            #expect(line.kind == .helpers)
            #expect(line.text == phrase + "…")
            #expect(line.tone == .secondary)
        }
    }
}
