import Foundation
import Testing
@testable import HermesHQNative

extension BotStoreTests {
    /// [701] Only a turn makes a bot say Working…: its helpers (subagents) or background tasks alone say
    /// "Helpers working…" in a quiet tone, and a turn that runs on top still wins.
    @Test func helpersAloneAnimateWithoutClaimingTheBotHasATurn() async throws {
        let client = BotsFakeGatewayClient()
        client.on("profiles.list") { _ in BotsTest.profilesResult([BotsTest.row("ivy", canonical: BotsTest.session("c", preview: "Done", lastActive: 1))]) }
        let store = makeStore(client)
        #expect(await BotsTest.waitUntil { store.phase == .full })
        store.setHelperChats("ivy", ["c"])
        var bot = store.bot(named: "ivy")!
        #expect(bot.isWorking == false)
        #expect(bot.helpersRunning == true)
        #expect(store.secondLine(for: bot).text == "Helpers working…", "no phrase yet")
        store.setSteps(["ivy": ["c": "1 helper working"]])       // the phrase the chat's helpers give (liveWorkPhrase)
        bot = store.bot(named: "ivy")!
        #expect(store.secondLine(for: bot).text == "1 helper working…")
        #expect(BotList.secondLine(bot) == ("1 helper working…", .secondary), "quiet, not the working tint")
        #expect(store.secondLine(for: bot).kind == .helpers)
        #expect(store.secondLine(for: bot).tone == .secondary)
        #expect(BotList.rowStatus(bot) == .helpers)
        #expect(BotList.rowBadge(bot) == .working, "animate live helpers")
        #expect(BotList.showsArc(bot, ring: true), "animate live helpers")
        store.setSteps([:])                                      // (a turn's own steps replace the helpers' phrase)
        store.setWorkingChats("ivy", ["c"])                      // its own turn starts again
        bot = store.bot(named: "ivy")!
        #expect(bot.isWorking == true)
        #expect(bot.helpersRunning == false)
        #expect(store.secondLine(for: bot).text == "Working…")
        store.setWorkingChats("ivy", [])                         // the turn ends, the helpers still run
        #expect(store.bot(named: "ivy")?.helpersRunning == true)
        store.setHelperChats("ivy", [])                          // they end: the preview is back
        bot = store.bot(named: "ivy")!
        #expect(bot.helpersRunning == false)
        #expect(store.secondLine(for: bot).text == "Done")
        store.stop()
    }
}
