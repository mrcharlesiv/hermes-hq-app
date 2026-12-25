import Foundation
import Testing
@testable import HermesWatch

// The bot menu and its thinking gauge (#1149). Made-up models, gateways and sessions only (example.com).

private let opus = WatchModelChoice(id: "claude-opus-5-5", name: "Opus 5.5", provider: "anthropic", providerName: "Anthropic")
private let sonnet = WatchModelChoice(id: "claude-sonnet-5", name: "Sonnet 5", provider: "anthropic",
                                      efforts: ["low", "medium", "high", "max"])
private let gpt = WatchModelChoice(id: "gpt-5.4", name: "GPT 5.4", provider: "openai",
                                   efforts: ["minimal", "low", "medium", "high", "xhigh"], canTurnOff: false)
private let flash = WatchModelChoice(id: "flash-1", name: "Flash", provider: "openrouter", efforts: [])

@Suite("Thinking gauge arc") struct WatchGaugeArcTests {
    private let eight = WatchGaugeArc(count: 8)

    @Test func theArcRunsFromHalfPastSevenOverTheTopToHalfPastFour() {
        #expect(eight.clockAngle(0) == 225)                  // lower left: Off
        #expect(eight.clockAngle(7) == 135)                  // lower right: Ultra
        #expect(abs(eight.clockAngle(3) - 340.71) < 0.01)    // Medium, just left of the top
        #expect(abs(eight.clockAngle(4) - 19.29) < 0.01)
        #expect(WatchGaugeArc(count: 1).clockAngle(0) == 0)  // a single control sits at the top
    }

    @Test func aFingerPicksTheNearestControl() {
        #expect(eight.index(clockAngle: 225) == 0)
        #expect(eight.index(clockAngle: 270) == 1)          // 9 o'clock: 45° along, a step is 38.6°
        #expect(eight.index(clockAngle: 0) == 4)            // the top is half-way: rounds up
        #expect(eight.index(clockAngle: 90) == 6)
        #expect(eight.index(clockAngle: 135) == 7)
        for i in 0..<8 { #expect(eight.index(clockAngle: eight.clockAngle(i)) == i) }
    }

    @Test func theGapUnderTheArcPicksNothingExceptNextToItsEnds() {
        #expect(eight.index(clockAngle: 180) == nil)         // 6 o'clock
        #expect(eight.index(clockAngle: 160) == nil)
        #expect(eight.index(clockAngle: 200) == nil)
        #expect(eight.index(clockAngle: 150) == 7)           // just past the end: the last control
        #expect(eight.index(clockAngle: 212) == 0)           // just before the start: Off
    }

    @Test func aPointOnScreenMapsByItsAngleAndTheCentreIsLeftToTheCheck() {
        let center = CGPoint(x: 100, y: 100)
        #expect(eight.index(at: CGPoint(x: 100, y: 10), center: center, radius: 80) == 4)   // straight up
        #expect(eight.index(at: CGPoint(x: 20, y: 100), center: center, radius: 80) == 1)   // left
        #expect(eight.index(at: CGPoint(x: 160, y: 160), center: center, radius: 80) == 7)  // lower right
        #expect(eight.index(at: CGPoint(x: 100, y: 180), center: center, radius: 80) == nil) // the gap
        #expect(eight.index(at: CGPoint(x: 110, y: 95), center: center, radius: 80) == nil)  // on the check
        for i in 0..<8 {
            #expect(eight.index(at: eight.point(i, center: center, radius: 80), center: center, radius: 80) == i)
        }
    }

    @Test func fewerLevelsSpreadOverTheSameArc() {
        let four = WatchGaugeArc(count: 4)
        #expect(four.clockAngle(0) == 225)
        #expect(four.clockAngle(3) == 135)
        #expect(four.clockAngle(1) == 315)
        #expect(four.index(clockAngle: 300) == 1)
        #expect(four.index(clockAngle: 10) == 2)
        #expect(WatchGaugeArc(count: 0).index(clockAngle: 0) == nil)
    }

    @Test func theCrownStopsOncePerLevelAndNotPastTheEnds() {
        #expect(eight.index(crown: 0) == 0)
        #expect(eight.index(crown: 2.4) == 2)
        #expect(eight.index(crown: 2.6) == 3)
        #expect(eight.index(crown: -3) == 0)
        #expect(eight.index(crown: 12) == 7)
        #expect(eight.index(crown: .nan) == 0)
        #expect(WatchGaugeArc(count: 4).index(crown: 7) == 3)
    }

    @Test func theWristFeelsEachLevelRisingHarderTowardsTheTop() {
        let all = WatchThinking.scale
        #expect(WatchGaugeHaptic.step(from: 2, to: 3, levels: all) == .click)    // low → medium
        #expect(WatchGaugeHaptic.step(from: 3, to: 4, levels: all) == .rise)     // → high
        #expect(WatchGaugeHaptic.step(from: 5, to: 6, levels: all) == .rise)     // → max
        #expect(WatchGaugeHaptic.step(from: 6, to: 7, levels: all) == .peak)     // → ultra, the top
        #expect(WatchGaugeHaptic.step(from: 7, to: 6, levels: all) == .click)    // down
        #expect(WatchGaugeHaptic.step(from: 1, to: 0, levels: all) == .off)      // into Off
        #expect(WatchGaugeHaptic.step(from: 3, to: 3, levels: all) == nil)
        let sonnetLevels = WatchThinking.levels(for: sonnet)
        #expect(WatchGaugeHaptic.step(from: 3, to: 4, levels: sonnetLevels) == .peak)   // Max is Sonnet's top
    }
}

@Suite("Thinking levels of a model") struct WatchThinkingTests {
    @Test func offComesFirstWhenTheModelCanTurnThinkingOff() {
        #expect(WatchThinking.levels(for: opus) == WatchThinking.scale)
        #expect(WatchThinking.levels(for: sonnet) == ["none", "low", "medium", "high", "max"])
        #expect(WatchThinking.levels(for: gpt) == ["minimal", "low", "medium", "high", "xhigh"])   // no Off
        #expect(WatchThinking.levels(for: flash).isEmpty)                                         // doesn't think
        #expect(WatchThinking.levels(for: nil) == WatchThinking.scale)
    }

    @Test func theCatalogsOrderIsTheScalesAndUnknownLevelsGoLast() {
        let odd = WatchModelChoice(id: "m", name: "M", provider: "p", efforts: ["high", "extra_deep", "low", "none"])
        #expect(WatchThinking.levels(for: odd) == ["none", "low", "high", "extra_deep"])
        #expect(WatchThinking.label("extra_deep") == "Extra Deep")
        #expect(WatchThinking.label("xhigh") == "Extra High")
        #expect(WatchThinking.label("none") == "Off")
    }

    @Test func aLevelTheModelDoesntTakeBecomesTheNearestOne() {
        let levels = WatchThinking.levels(for: sonnet)
        #expect(WatchThinking.nearest("medium", in: levels) == "medium")
        #expect(WatchThinking.nearest("minimal", in: levels) == "none")      // a tie goes to the lower level
        #expect(WatchThinking.nearest("xhigh", in: levels) == "high")
        #expect(WatchThinking.nearest("ultra", in: levels) == "max")
        #expect(WatchThinking.nearest("none", in: WatchThinking.levels(for: gpt)) == "minimal")
        #expect(WatchThinking.nearest("weird", in: levels) == "medium")      // unknown: Hermes' default
        #expect(WatchThinking.nearest("high", in: []) == nil)
    }

    @Test func pickingAModelBringsItsLevelsAndKeepsTheLevelWhenItCan() {
        let chat = WatchChatSettings(model: opus, level: "ultra")
        let onSonnet = chat.choosing(sonnet)
        #expect(onSonnet.model == sonnet)
        #expect(onSonnet.level == "max")
        #expect(onSonnet.levels == ["none", "low", "medium", "high", "max"])
        #expect(WatchChatSettings(model: opus, level: "none").choosing(gpt).level == "minimal")
        #expect(WatchChatSettings(model: opus, level: "high").choosing(gpt).level == "high")
        let onFlash = chat.choosing(flash)
        #expect(onFlash.levels.isEmpty)
        #expect(onFlash.level == "ultra")                // kept for when a thinking model is picked again
        #expect(onFlash.choosing(opus).level == "ultra")
    }

    @Test func configValuesReadAsLevels() {
        #expect(WatchThinking.normalize(false) == "none")
        #expect(WatchThinking.normalize("Disabled") == "none")
        #expect(WatchThinking.normalize(" High ") == "high")
        #expect(WatchThinking.normalize("") == nil)
        #expect(WatchThinking.normalize(nil) == nil)
        #expect(WatchThinking.normalize(true) == nil)
    }

    @Test func theMenuOpensTheGaugeOnlyForAModelThatThinks() {
        #expect(WatchBotMenuPhase.menu.openingGauge(levels: WatchThinking.scale) == .gauge)
        #expect(WatchBotMenuPhase.menu.openingGauge(levels: []) == .menu)
        #expect(WatchBotMenuPhase.gauge.closingGauge() == .menu)
    }
}

@Suite("Bot menu models from the iPhone") struct WatchBotMenuHandoffTests {
    private func account(models: [WatchModelChoice]?) -> WatchAccount {
        WatchAccount(id: "acct-1", label: "Studio", url: "https://hermes.example.com", cookies: [], bearer: "token-1",
                     bearerExpiresAt: nil, access: nil, overSSH: false,
                     bots: [.init(profile: "otto", name: "Otto", session: "20260101_090000_aa0001")], models: models)
    }

    @Test func theFavouritesSurviveTheTripWithTheirLevels() throws {
        let handoff = WatchHandoff(current: "acct-1", accounts: [account(models: [opus, gpt, flash])])
        let decoded = try #require(WatchHandoff.decode(try handoff.encoded()))
        #expect(decoded == handoff)
        let models = try #require(decoded.active?.models)
        #expect(models.map(\.key) == ["anthropic::claude-opus-5-5", "openai::gpt-5.4", "openrouter::flash-1"])
        #expect(models[0].efforts == nil)              // the whole scale
        #expect(models[1].canTurnOff == false)
        #expect(models[2].efforts == [])               // doesn't think
    }

    @Test func anOlderIPhonesHandoffHasNoModelsAndStillReads() throws {
        let old = #"{"version":1,"current":"acct-1","accounts":[{"id":"acct-1","label":"Studio","url":"https://hermes.example.com","cookies":[],"bearer":"token-1","overSSH":false,"bots":[]}]}"#
        let decoded = try #require(WatchHandoff.decode(Data(old.utf8)))
        #expect(decoded.active?.models == nil)
        let sparse = #"{"version":1,"current":"acct-1","accounts":[{"id":"acct-1","label":"Studio","url":"https://hermes.example.com","cookies":[],"overSSH":false,"bots":[],"models":[{"id":"m-1","provider":"p","future":true}]}]}"#
        let model = try #require(WatchHandoff.decode(Data(sparse.utf8))?.active?.models?.first)
        #expect(model.name == "m-1")
        #expect(model.canTurnOff)
        #expect(model.thinks)
    }
}

@Suite("Bot menu wire") struct WatchSettingsWireTests {
    @Test func theChatsStoredModelAndLevelAreRead() throws {
        let row: [String: Any] = ["id": "20260101_090000_aa0001", "model": "claude-sonnet-5",
                                  "model_config": #"{"provider":"anthropic","reasoning_config":{"enabled":true,"effort":"high"}}"#]
        let stored = try #require(WatchSettingsWire.session(try JSONSerialization.data(withJSONObject: row)))
        #expect(stored == .init(model: "claude-sonnet-5", provider: "anthropic", level: "high"))
        let off: [String: Any] = ["model": "gpt-5.4", "model_config": #"{"provider":"openai","reasoning_config":{"enabled":false}}"#]
        #expect(WatchSettingsWire.session(try JSONSerialization.data(withJSONObject: off))?.level == "none")
        let plain: [String: Any] = ["model": "gpt-5.4", "model_config": NSNull()]
        #expect(WatchSettingsWire.session(try JSONSerialization.data(withJSONObject: plain)) == .init(model: "gpt-5.4", provider: "", level: nil))
        #expect(WatchSettingsWire.session(Data(#"{"model":""}"#.utf8)) == nil)
        #expect(WatchSettingsWire.level(config: Data(#"{"agent":{"reasoning_effort":"low"}}"#.utf8)) == "low")
        #expect(WatchSettingsWire.level(config: Data(#"{"agent":{"reasoning_effort":false}}"#.utf8)) == "none")
        #expect(WatchSettingsWire.level(config: Data(#"{"agent":{}}"#.utf8)) == nil)
        #expect(WatchSettingsWire.sessionPath("a/b c") == "/api/sessions/a%2Fb%20c")
    }

    @Test func aModelNotStarredIsShownByItsId() {
        #expect(WatchSettingsWire.choice(model: "claude-opus-5-5", provider: "anthropic", favorites: [opus]) == opus)
        #expect(WatchSettingsWire.choice(model: "claude-opus-5-5", provider: "", favorites: [opus]) == opus)
        let other = WatchSettingsWire.choice(model: "vendor/model-9", provider: "openrouter", favorites: [opus])
        #expect(other.name == "model-9")
        #expect(other.key == "openrouter::vendor/model-9")
    }

    @Test func theRelayMessageRoundTripsAndOnlyReadsWithoutAChange() throws {
        let read = WatchRelaySettings(profile: "otto", name: "Otto")
        #expect(read.reads)
        #expect(WatchRelaySettings(read.dictionary) == read)
        let change = WatchRelaySettings(profile: "otto", name: "Otto", model: "gpt-5.4", provider: "openai", reasoning: "high")
        #expect(!change.reads)
        #expect(WatchRelaySettings(change.dictionary) == change)
        #expect(WatchRelayMessage(change.dictionary) == nil)          // an iPhone never sends it as a message
        #expect(WatchRelaySettings(WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi").dictionary) == nil)
        #expect(WatchRelaySettings(["watchRelay": "settings", "profile": ""]) == nil)
        let state = try #require(WatchRelaySettings.state(in: WatchRelaySettings.reply(model: "gpt-5.4", provider: "openai", reasoning: "")))
        #expect(state.settings(favorites: [gpt]) == WatchChatSettings(model: gpt, level: "medium"))   // provider default
        #expect(WatchRelaySettings.state(in: WatchRelayMessage.reply(error: "Not changed.")) == nil)
        #expect(WatchRelaySettings.failure(words: "Not sent.") == .oldPhone)
    }

    @Test func aSettingsMessageNamesItsGatewayAndAMessageKeepsBothItsGatewayAndItsDevice() throws {
        let change = WatchRelaySettings(profile: "otto", name: "Otto", model: "gpt-5.4", provider: "openai", gateway: "b")
        #expect(WatchRelaySettings(change.dictionary) == change)
        #expect(WatchRelaySettings(change.dictionary)?.gateway == "b")
        #expect(WatchRelaySettings(WatchRelaySettings(profile: "otto", name: "Otto").dictionary)?.gateway == nil)   // an older watch
        let message = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi", deviceName: "Studio Watch", gateway: "b")
        #expect(WatchRelayMessage(message.dictionary)?.gateway == "b")
        #expect(WatchRelayMessage(message.dictionary)?.deviceName == "Studio Watch")
        #expect(WatchRelayMessage.otherGatewaySettings.hasPrefix("Not changed."))
    }
}

@Suite("Bot menu sources") @MainActor struct WatchBotMenuSourceTests {
    @Test func theDemoChangesAChatInMemory() async throws {
        let demo = DemoWatchConversationSource()
        demo.settingsDelay = .zero
        #expect(demo.favoriteModels.count == 4)
        let atlas = try #require(demo.chatSettings(for: "atlas"))
        #expect(atlas.level == "medium")
        let next = atlas.choosing(demo.favoriteModels[1])
        _ = try await demo.applyChatSettings(next, for: "atlas")
        #expect(demo.chatSettings(for: "atlas") == next)
        demo.setLevel("ultra", for: "atlas")
        #expect(demo.chatSettings(for: "atlas")?.level == "ultra")
    }
}

@Suite("Thinking gauge feel") struct WatchGaugeFeelTests {
    private func feel(_ level: String) -> WatchGaugeFeel {
        WatchGaugeFeel(strength: WatchGaugeFeel.strength(level: level, index: 0, count: 8))
    }

    @Test func higherLevelsAreFasterThickerAndStronger() {
        let all = WatchThinking.scale.map(feel)
        for (a, b) in zip(all, all.dropFirst()) {
            #expect(b.period < a.period || a.period == 2.4 && b.period == 2.4)
            #expect(b.thickness > a.thickness)
            #expect(b.intensity > a.intensity)
        }
        #expect(abs(feel("minimal").period - 2.4) < 0.001)
        #expect(abs(feel("ultra").period - 0.6) < 0.001)
        #expect(abs(feel("minimal").thickness * 203 - 3) < 0.05)   // a 49 mm gauge is about 203 pt wide
        #expect(abs(feel("ultra").thickness * 203 - 9) < 0.05)
        #expect(feel("ultra").intensity == 1)
    }

    @Test func offHasNoRunningLight() {
        #expect(feel("none").flow == 0)
        #expect(feel("minimal").flow == 1)
    }

    @Test func strengthFollowsTheScaleNotTheModelsList() {
        let sonnetMax = WatchGaugeFeel.strength(level: "max", index: 3, count: 4)
        #expect(sonnetMax == 6.0 / 7)
        #expect(WatchGaugeFeel.strength(level: "odd", index: 1, count: 3) == 0.5)
    }

    /// The wait from the last lit control back to the first matches the step between two controls.
    @Test func theLoopWaitsOneStepBeforeTheFirstControlAgain() {
        let count = 8, step = 1.0 / 7
        for lit in [2, 4, 7] {
            let length = Double(lit) * step
            let cycle = WatchGaugeFeel.cycle(length: length, count: count)
            // In path units the whole cycle is the lit path plus one step of darkness.
            #expect(abs(cycle * length - (length + step)) < 1e-9)
            #expect(WatchGaugeFeel.lightPlace(0, length: length, count: count) == 0)
            #expect(abs(WatchGaugeFeel.lightPlace(1 / cycle, length: length, count: count) - 1) < 1e-9)
            #expect(WatchGaugeFeel.lightPlace(0.999, length: length, count: count) > 1)   // the dark gap
        }
        #expect(WatchGaugeFeel.cycle(length: 0.5, count: 1) == 1)
    }
}
