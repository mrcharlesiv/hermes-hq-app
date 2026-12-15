// [chats-under] Which of a bot's chats the Bots page lists under its row, and how the choice is kept.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite(.serialized)
struct ChatsUnderBotsTests {
    private func chat(_ id: String, _ bot: String = "default", hoursAgo: Double, pinned: Bool = false,
                      archived: Bool = false) -> SessionSummary {
        var session = SessionSummary(id: id, profile: bot, title: id, preview: nil,
                                     lastActive: Date().addingTimeInterval(-hoursAgo * 3600), source: "desktop",
                                     unread: false, isRunning: false)
        session.pinned = pinned
        session.archived = archived
        return session
    }

    private var list: [SessionSummary] {
        [chat("p1", hoursAgo: 90, pinned: true), chat("p2", hoursAgo: 200, pinned: true),
         chat("a", hoursAgo: 1), chat("b", hoursAgo: 3), chat("c", hoursAgo: 5), chat("d", hoursAgo: 8),
         chat("x", "otto", hoursAgo: 0.5), chat("old", hoursAgo: 0.1, archived: true)]
    }

    /// [Mac AAA rest 2026-11-17] A chat with no title under its bot is named by its first words, else "Untitled Chat",
    /// as its Sessions row and the Mac sidebar name it (it was a blank row with only its time).
    @Test func untitledChatIsNamed() {
        var session = chat("u", hoursAgo: 1)
        session.title = "  "
        session.preview = "Draft the weekly newsletter"
        #expect(BotChatRowView.label(session, time: "1h").hasPrefix("Draft the weekly newsletter, "))
        session.preview = nil
        #expect(BotChatRowView.label(session, time: "1h") == "Untitled Chat, 1h")
    }

    @Test func pinnedThenNewest() {
        let picked = BotChatsUnder.pick(list, bot: "default", choice: BotChatsChoice(mode: .recent, count: 2))
        #expect(picked.shown.map(\.id) == ["p1", "p2", "a", "b"])
        #expect(picked.more == 2, "c and d are left for Sessions")
    }

    @Test func pinnedOnly() {
        let picked = BotChatsUnder.pick(list, bot: "default", choice: BotChatsChoice(mode: .pinned, count: 3))
        #expect(picked.shown.map(\.id) == ["p1", "p2"])
        #expect(picked.more == 4)
    }

    @Test func pinIconCountsOnlyChatsShownUnderThisBot() {
        let pin = chat("pin", hoursAgo: 2, pinned: true), other = chat("other", hoursAgo: 1)
        let rows = [pin, other, chat("elsewhere", "otto", hoursAgo: 1, pinned: true)]
        let choice = BotChatsChoice(mode: .pinned, count: 2)
        let solo = BotChatsUnder.pick(rows, bot: "default", choice: choice)
        #expect(solo.shown == [pin] && solo.more == 1)
        #expect(!BotChatsUnder.showsPin(for: pin, among: solo.shown))
        #expect(BotChatRowView.label(pin, time: "") == "pin, Pinned")

        let withShortcut = BotChatsUnder.pick(rows, bot: "default", choice: choice, shortcuts: [other])
        #expect(withShortcut.shown.map { BotChatsUnder.showsPin(for: $0, among: withShortcut.shown) } == [false, true])
        let twoPins = BotChatsUnder.pick(list, bot: "default", choice: choice)
        #expect(twoPins.shown.map { BotChatsUnder.showsPin(for: $0, among: twoPins.shown) } == [true, true])
    }

    @Test func offListsNothing() {
        let picked = BotChatsUnder.pick(list, bot: "default", choice: BotChatsChoice(mode: .off, count: 2))
        #expect(picked.shown.isEmpty)
        #expect(picked.more == 0)
    }

    @Test func onlyTheBotsOwnLiveChats() {
        let picked = BotChatsUnder.pick(list, bot: "otto", choice: .standard)
        #expect(picked.shown.map(\.id) == ["x"])
        #expect(picked.more == 0)
        let all = BotChatsUnder.pick(list, bot: "default", choice: BotChatsChoice(mode: .recent, count: 5))
        #expect(!all.shown.contains { $0.id == "old" }, "archived chats stay out")
    }

    @Test func shortcutsLeadEveryModeWithoutLeakingOrCountingTwice() {
        let kept = chat("kept", hoursAgo: 900)
        let chosen = [kept, list[0], kept, chat("kept", "otto", hoursAgo: 1), list.last!]
        for mode in BotChatsMode.allCases {
            let result = BotChatsUnder.pick(list, bot: "default", choice: .init(mode: mode, count: 1), shortcuts: chosen)
            #expect(result.shown.prefix(2).map(\.id) == ["kept", "p1"])
            #expect(Set(result.shown.map(\.id)).count == result.shown.count)
            #expect(result.shown.allSatisfy { $0.profile == "default" && !$0.archived })
            #expect(!result.shown[0].pinned)
            if mode == .off { #expect(result.shown.count == 2 && result.more == 0) }
            else { #expect(result.more + result.shown.count == 7, "six visible chats plus the one explicit exception") }
        }
        let other = BotChatsUnder.pick([], bot: "otto", choice: .initial, shortcuts: [kept])
        #expect(other.shown.isEmpty && other.more == 0, "same session id on another bot is not selected")
    }

    @Test func shortcutPersistsByAccountAndSyncsRemovalsWithoutResurrectingThem() throws {
        let dir = BotsTest.tempDirectory()
        func make(_ account: GatewayAccount) -> SessionStore {
            SessionStore(client: BotsFakeGatewayClient(), account: account, cacheDirectory: dir, timing: .fast, autoStart: false)
        }
        let first = make(.botsTestAccount), selected = chat("a", hoursAgo: 2), other = chat("a", "otto", hoursAgo: 1)
        first.setBotShortcut(selected, true)
        let base = first.syncValue()
        RosterDiskWriter.shared.flush()
        let again = make(.botsTestAccount)
        #expect(again.hasBotShortcut(selected) && !again.hasBotShortcut(other))
        var account = GatewayAccount.botsTestAccount; account.id += "-other"
        #expect(!make(account).hasBotShortcut(selected))
        first.setBotShortcut(selected, false)
        again.setBotShortcut(other, true)
        first.adoptSynced(again.syncValue(), merge: .rebase, base: base)
        #expect(first.hasBotShortcut(other) && !first.hasBotShortcut(selected))
        again.adoptSynced(first.syncValue(), merge: .replace, base: base)
        #expect(again.hasBotShortcut(other) && !again.hasBotShortcut(selected))
        again.adoptSynced(["sortBy": "updated"], merge: .replace, base: nil)
        #expect(again.hasBotShortcut(other), "older app versions don't erase the shortcut")
        #expect(try JSONDecoder().decode(SessionsDeviceState.self, from: Data("{}".utf8)).botChatShortcuts.isEmpty)
    }

    @Test func offPageShortcutReadsOnlyItsExactLiveChatAndNeverAddsItToRecents() async throws {
        let client = BotsFakeGatewayClient()
        let store = SessionStore(client: client, account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: .fast, autoStart: false)
        defer { store.stop() }
        let ids = ["old", "hidden", "archived", "prefix", "other-profile", "deleted"]
        for id in ids { store.setBotShortcut(chat(id, "otto", hoursAgo: 800), true) }
        let sidebar = SessionStore.sidebarPath
        client.onREST { _, path, query, _ in
            if path == sidebar { return SessionActionsTests.sidebar([]) }
            let id = String(path.split(separator: "/").last ?? "")
            guard ids.contains(id), query.contains(URLQueryItem(name: "profile", value: "otto")), id != "deleted" else {
                throw HTTPError(status: 404, body: nil)
            }
            let detail: JSONValue = ["id": .string(id == "prefix" ? "prefix-other" : id),
                "profile": .string(id == "other-profile" ? "ivy" : "otto"), "title": "Old thread", "source": "desktop",
                "hidden": .bool(id == "hidden"), "archived": .bool(id == "archived")]
            return try detail.encoded()
        }
        store.start()
        await store.refresh()
        await store.shortcutRead?.value
        #expect(store.botShortcutRows.map(\.id) == ["old"])
        #expect(store.sessions.isEmpty && store.sessionsOutsideKeptProjects().isEmpty)
        #expect(client.restCalls.filter { $0.path.hasPrefix("/api/sessions/") }.count == ids.count)
        store.refreshOffPageShortcuts()
        #expect(store.shortcutRead == nil, "redrawing or refreshing doesn't repeatedly look up an old chat")
        let old = try #require(store.botShortcutRows.first)
        store.forget(id: old.id, profile: old.profile)
        #expect(store.botShortcutRows.isEmpty && store.hasBotShortcut(old), "Archive hides the shortcut immediately")
        store.forget(id: old.id, profile: old.profile, deleting: true)
        #expect(!store.hasBotShortcut(old), "deleting the underlying chat also removes its saved shortcut")
    }

    @Test func shortcutFollowsCompactionButNotAForkOrAnotherProfile() throws {
        let store = SessionStore(client: BotsFakeGatewayClient(), account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: .fast, autoStart: false)
        let old = chat("root", "otto", hoursAgo: 6)
        store.setBotShortcut(old, true)
        // Another device selected the newer segment before it knew the two ids belonged to one chat.
        let newer = BotChatShortcut(profile: "otto", id: "next")
        store.adoptSynced(["botChatShortcuts": .array([newer.json])], merge: .firstContact, base: nil)
        var current = SidebarSessionRow(id: "next", profile: "otto", title: "Current segment", source: "desktop")
        current.lineageRootId = "root"
        var fork = SidebarSessionRow(id: "fork", profile: "otto", title: "Fork", source: "desktop")
        fork.parentSessionId = "root"
        var other = current; other.profile = "ivy"
        store.recents = [fork, current, other]; store.rebuild()
        #expect(store.botShortcutRows.map(\.id) == ["next"])
        let moved = try #require(store.botShortcutRows.first)
        #expect(moved.profile == "otto" && store.hasBotShortcut(moved))
        store.setBotShortcut(moved, false)
        #expect(store.botShortcutRows.isEmpty && !store.hasBotShortcut(old))
    }

    @Test func pinsAreCapped() {
        let pins = (0..<8).map { chat("p\($0)", hoursAgo: Double($0), pinned: true) }
        let picked = BotChatsUnder.pick(pins, bot: "default", choice: BotChatsChoice(mode: .pinned, count: 2))
        #expect(picked.shown.count == BotChatsUnder.maxPinned)
        #expect(picked.more == 8 - BotChatsUnder.maxPinned)
    }

    @Test func activeChats() {
        var waiting = chat("w", hoursAgo: 6); waiting.status = .needsInput
        var working = chat("r", hoursAgo: 2); working.isRunning = true
        var unread = chat("u", hoursAgo: 1); unread.unread = true
        let quiet = chat("q", hoursAgo: 0.5, pinned: true)
        let picked = BotChatsUnder.pick([quiet, unread, working, waiting], bot: "default", choice: BotChatsChoice(mode: .active, count: 2))
        #expect(picked.shown.map(\.id) == ["w", "r", "u"], "waiting first, then working, then unread; pins don't count")
        #expect(picked.more == 1)
    }

    @Test func offUntilChosen() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: BotChatsPrefs.key)
        defer { defaults.set(saved, forKey: BotChatsPrefs.key) }
        defaults.removeObject(forKey: BotChatsPrefs.key)
        #expect(BotChatsPrefs.all.mode == .off, "nobody's page changes until they choose")
    }

    @Test func styleStartsAsBranches() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: BotChatsStyle.key)
        defer { defaults.set(saved, forKey: BotChatsStyle.key) }
        defaults.removeObject(forKey: BotChatsStyle.key)
        #expect(BotChatsStyle.saved == .branch)
        for style in BotChatsStyle.allCases {
            BotChatsStyle.saved = style
            #expect(BotChatsStyle.saved == style)
        }
        #expect(BotChatsStyle.allCases.map(\.title) == [
            "Curved Elbows", "Swept Arrows", "Spline Fan", "Tapered Quill", "Metro Track", "Soft Rail",
            "Line", "Dividers", "No Line",
        ])
    }

    @Test func choicesRoundTrip() {
        for choice in [BotChatsChoice(mode: .off, count: 2), BotChatsChoice(mode: .active, count: 2), BotChatsChoice(mode: .pinned, count: 2),
                       BotChatsChoice(mode: .recent, count: 5)] {
            #expect(BotChatsChoice(stored: choice.stored)?.mode == choice.mode)
        }
        #expect(BotChatsChoice(stored: "recent:3")?.count == 3)
        #expect(BotChatsChoice(stored: "recent:4")?.count == 2, "an odd count falls back")
        #expect(BotChatsChoice(stored: "nonsense") == nil)
        #expect(BotChatsChoice.standard.summary == "Pinned + 2 recent")
    }

    @Test func aBotsOwnChoiceWins() {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: BotChatsPrefs.key), defaults.object(forKey: BotChatsPrefs.botsKey))
        defer {
            defaults.set(saved.0, forKey: BotChatsPrefs.key)
            defaults.set(saved.1, forKey: BotChatsPrefs.botsKey)
        }
        BotChatsPrefs.all = BotChatsChoice(mode: .recent, count: 3)
        BotChatsPrefs.setOwn(BotChatsChoice(mode: .off, count: 2), for: "otto")
        #expect(BotChatsPrefs.choice(for: "otto").mode == .off)
        #expect(BotChatsPrefs.choice(for: "default") == BotChatsChoice(mode: .recent, count: 3))
        BotChatsPrefs.setOwn(nil, for: "otto")
        #expect(BotChatsPrefs.own("otto") == nil, "Same as All Bots clears it")
    }

    /// [#1263] All Gateways: two gateways can each have a bot named `default`. A bot's own choice is kept per gateway;
    /// a choice saved before (the bare profile) still counts, until that bot's choice is changed.
    @Test func aBotsOwnChoiceIsPerGateway() {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: BotChatsPrefs.key), defaults.object(forKey: BotChatsPrefs.botsKey))
        defer {
            defaults.set(saved.0, forKey: BotChatsPrefs.key)
            defaults.set(saved.1, forKey: BotChatsPrefs.botsKey)
        }
        let a = "http://127.0.0.1:9711|a", b = "http://127.0.0.1:9712|b"
        defaults.removeObject(forKey: BotChatsPrefs.botsKey)
        BotChatsPrefs.all = BotChatsChoice(mode: .recent, count: 3)
        BotChatsPrefs.setOwn(BotChatsChoice(mode: .off, count: 2), for: "default", account: a)
        #expect(BotChatsPrefs.choice(for: "default", account: a).mode == .off)
        #expect(BotChatsPrefs.choice(for: "default", account: b) == BotChatsChoice(mode: .recent, count: 3),
                "the other gateway's bot of the same name follows All Bots")
        BotChatsPrefs.setOwn(BotChatsChoice(mode: .pinned, count: 2), for: "default", account: b)
        #expect(BotChatsPrefs.choice(for: "default", account: a).mode == .off)
        #expect(BotChatsPrefs.choice(for: "default", account: b).mode == .pinned)
        BotChatsPrefs.setOwn(nil, for: "default", account: a)
        #expect(BotChatsPrefs.own("default", account: a) == nil)
        #expect(BotChatsPrefs.own("default", account: b)?.mode == .pinned)

        // Saved before gateways were told apart: read for either gateway, and a cleared choice stays cleared.
        defaults.set(["default": BotChatsChoice(mode: .off, count: 2).stored], forKey: BotChatsPrefs.botsKey)
        #expect(BotChatsPrefs.own("default", account: a)?.mode == .off)
        #expect(BotChatsPrefs.own("default")?.mode == .off)
        BotChatsPrefs.setOwn(nil, for: "default", account: a)
        #expect(BotChatsPrefs.own("default", account: a) == nil)
    }

    /// [mac] The Mac's sidebar lists chats only while some bot does, and hears each change of choice.
    @Test func inUseAndChanges() {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: BotChatsPrefs.key), defaults.object(forKey: BotChatsPrefs.botsKey))
        defer {
            defaults.set(saved.0, forKey: BotChatsPrefs.key)
            defaults.set(saved.1, forKey: BotChatsPrefs.botsKey)
        }
        final class Heard: @unchecked Sendable { var count = 0 }
        let heard = Heard()
        let token = NotificationCenter.default.addObserver(forName: BotChatsPrefs.changed, object: nil, queue: nil) { _ in heard.count += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        defaults.removeObject(forKey: BotChatsPrefs.botsKey)
        BotChatsPrefs.all = .initial
        #expect(!BotChatsPrefs.inUse, "off for every bot")
        BotChatsPrefs.setOwn(BotChatsChoice(mode: .off, count: 2), for: "otto")
        #expect(!BotChatsPrefs.inUse, "a bot's own Off lists nothing either")
        BotChatsPrefs.setOwn(BotChatsChoice(mode: .pinned, count: 2), for: "otto")
        #expect(BotChatsPrefs.inUse, "one bot's own choice")
        BotChatsPrefs.setOwn(nil, for: "otto")
        BotChatsPrefs.all = .standard
        #expect(BotChatsPrefs.inUse)
        #expect(heard.count == 5)
    }

    /// A chat row's hover/selection box starts beside its title (leaving the branch connector whole) and stops above
    /// the last row's `tail` so the text and branch arm sit vertically centred in the box.
    @Test func chatHighlightInsetsClearBranchAndCenterContent() {
        let mid = BotChatsMetrics.highlightInsets(last: false)
        let last = BotChatsMetrics.highlightInsets(last: true)
        let branchEnd = BotChatsMetrics.lineX - BotChatsLine.width / 2 + BotChatsLine.branch
        #expect(mid.leading == BotChatsMetrics.textX - 6)
        #expect(mid.leading > branchEnd, "highlight starts past the horizontal branch tip")
        #expect(mid.trailing == DesktopRows.pressInset.trailing)
        #expect(mid.top == DesktopRows.pressInset.top)
        #expect(mid.bottom == DesktopRows.pressInset.bottom)
        #expect(last.leading == mid.leading && last.trailing == mid.trailing && last.top == mid.top)
        #expect(last.bottom == mid.bottom + BotChatsMetrics.tail)

        // Vertical centre of the highlight box matches the content height's centre on both non-last and last rows.
        let contentHeight = BotChatsMetrics.rowHeight
        let midBox = CGRect(x: 0, y: 0, width: 320, height: contentHeight)
            .inset(by: UIEdgeInsets(top: mid.top, left: mid.leading, bottom: mid.bottom, right: mid.trailing))
        let lastBox = CGRect(x: 0, y: 0, width: 320, height: contentHeight + BotChatsMetrics.tail)
            .inset(by: UIEdgeInsets(top: last.top, left: last.leading, bottom: last.bottom, right: last.trailing))
        #expect(midBox.height == lastBox.height)
        #expect(midBox.midY == contentHeight / 2)
        #expect(lastBox.midY == contentHeight / 2)

        #if targetEnvironment(macCatalyst)
        let list = UICollectionView(frame: CGRect(x: 0, y: 0, width: 320, height: 120), collectionViewLayout: UICollectionViewFlowLayout())
        let cell = UICollectionViewCell(frame: CGRect(x: 0, y: 0, width: 320, height: contentHeight + BotChatsMetrics.tail))
        list.addSubview(cell)
        var bg = UIBackgroundConfiguration.clear()
        bg.cornerRadius = MacSelection.radius
        bg.backgroundInsets = last
        cell.backgroundConfiguration = bg
        MacHover.debugHover(list, row: cell)
        let fill = cell.subviews.first { $0.backgroundColor == MacHover.rowFill }
        #expect(fill?.frame == lastBox)

        // When the row is no longer last, re-hovering updates the fill frame in place without removing it.
        cell.frame.size.height = contentHeight
        bg.backgroundInsets = mid
        cell.backgroundConfiguration = bg
        MacHover.debugHover(list, row: cell)
        #expect(fill?.frame == midBox)
        #endif
    }

    // MARK: - Same rows in the single-gateway list and All Gateways (issue 1248)

    /// Bot 1 has a pinned and an unpinned chat, bot 2 only unpinned ones, bot 3 only an archived one, bot 4 none.
    private var gatewayA: [SessionSummary] {
        [chat("pin", "bot1", hoursAgo: 40, pinned: true), chat("b1new", "bot1", hoursAgo: 1),
         chat("b2a", "bot2", hoursAgo: 2), chat("b2b", "bot2", hoursAgo: 4), chat("b2c", "bot2", hoursAgo: 6),
         chat("gone", "bot3", hoursAgo: 3, archived: true)]
    }

    /// The rows the list draws under each bot, in list order, the way both lists ask for them.
    private func drawn(_ choice: BotChatsChoice, opensMore: Bool) -> [(bot: String, chats: [String], more: Int, last: [Bool])] {
        ["bot1", "bot2", "bot3", "bot4"].map { bot in
            let picked = BotChatsUnder.pick(gatewayA, bot: bot, choice: choice)
            let laid = BotChatsUnder.rows(for: picked, opensMore: opensMore)
            return (bot, laid.chats.map(\.session.id), laid.more, laid.chats.map(\.last))
        }
    }

    // The one fixture the two lists are compared on. The roster has two gateways; "gw-a" is the one the app is on,
    // and it holds `gatewayA`'s bots (the only chats that are loaded).
    private func bot(_ id: String, pinned: Bool = false, hidden: Bool = false) -> Bot {
        Bot(id: id, name: id.capitalized, preview: nil, lastActive: nil, isWorking: false, unread: false,
            pinned: pinned, hidden: hidden)
    }

    private func source(_ id: String, bots: [Bot]) -> GatewayRosterBuilder.Source {
        .init(accountId: id, title: id, hostAndPort: "\(id).example.com", kind: .standard, tone: .online,
              statusLabel: nil, isPrimary: id == "gw-a", isHydrating: false, bots: bots, rooms: [])
    }

    private func roster(_ a: [Bot], _ b: [Bot]) -> UnifiedGatewayRoster {
        GatewayRosterBuilder.build(sources: [source("gw-a", bots: a), source("gw-b", bots: b)], savedOrder: ["gw-a", "gw-b"])
    }

    /// What the single-gateway list draws for bots `ids`: each bot's row (named by `row`), then its chats, as `withChats`
    /// asks for them.
    private func single(_ ids: [String], _ choice: BotChatsChoice, row: (String) -> String) -> [String] {
        ids.flatMap { id -> [String] in
            let picked = BotChatsUnder.pick(gatewayA, bot: id, choice: choice)
            return [row(id)] + BotChatsUnder.entries(for: id, picked: picked, opensMore: true).map(Self.label)
        }
    }

    private static func label(_ entry: BotChatsUnder.Entry) -> String {
        switch entry {
        case .scopedBot(let key): key
        case .scopedRoom(let key): "room:" + key
        case .chat(let bot, let row): "chat:\(bot):\(row.session.id)"
        case .more(let bot, let count): "more:\(bot):\(count)"
        }
    }

    /// Same rows as one gateway, now with a scoped owner key on each attached row.
    @Test(arguments: BotChatsMode.allCases)
    func allGatewaysListsWhatTheSingleGatewayListDoes(mode: BotChatsMode) throws {
        let ids = ["bot1", "bot2", "bot3", "bot4"]
        let roster = roster(ids.map { bot($0) }, [bot("bot1"), bot("other")])
        let choice = BotChatsChoice(mode: mode, count: 2)
        let all = BotChatsUnder.entries(for: roster.gateways[0], roster: roster, primaryId: "gw-a", opensMore: true) {
            BotChatsUnder.pick(self.gatewayA, bot: ScopedBotKey(wireKey: $0)!.profile, choice: choice)
        }
        let wire = Dictionary(uniqueKeysWithValues: roster.gateways[0].bots.map { ($0.bot.id, $0.wireKey) })
        let want = ids.flatMap { id -> [String] in
            let picked = BotChatsUnder.pick(gatewayA, bot: id, choice: choice)
            return [wire[id]!] + BotChatsUnder.entries(for: wire[id]!, picked: picked, opensMore: true).map(Self.label)
        }
        #expect(all.map(Self.label) == want, "in \(mode)")
        let other = BotChatsUnder.entries(for: roster.gateways[1], roster: roster, primaryId: "gw-a", opensMore: true) { _ in ([], 0) }
        #expect(other.allSatisfy { if case .scopedBot = $0 { true } else { false } }, "a cold gateway has no chat items")
    }

    /// Pinned bots (their own block in All Gateways) list their chats too, as the single-gateway Pinned rows do.
    @Test func pinnedBotsInAllGatewaysListTheirChats() {
        let roster = roster([bot("bot1", pinned: true), bot("bot2")], [bot("far", pinned: true)])
        let choice = BotChatsChoice(mode: .pinned, count: 2)
        let pick: (String) -> (shown: [SessionSummary], more: Int) = {
            let key = ScopedBotKey(wireKey: $0)!
            return BotChatsUnder.pick(key.accountId == "gw-a" ? self.gatewayA : [], bot: key.profile, choice: choice)
        }
        let rows = roster.pinnedBots.flatMap { BotChatsUnder.entries(for: $0, primaryId: "gw-a", opensMore: true, pick: pick) }
        let keys = Dictionary(uniqueKeysWithValues: roster.pinnedBots.map { ($0.bot.id, $0.wireKey) })
        #expect(rows.map(Self.label) == [keys["bot1"]!, "chat:\(keys["bot1"]!):pin", "more:\(keys["bot1"]!):1", keys["far"]!])
    }

    /// A hidden bot lists no chats.
    @Test func hiddenBotsListNoChats() {
        let roster = roster([bot("bot1", hidden: true)], [])
        let item = roster.hiddenBots[0]
        let rows = BotChatsUnder.entries(for: item, primaryId: "gw-a", opensMore: true) { _ in (self.gatewayA, 0) }
        #expect(rows == [.scopedBot(item.wireKey)])
    }

    /// The pin shows only when the bot lists chats that are not all pinned (Pinned + Recent, bot 1: pin, then new).
    @Test func showsPinOnlyWhereThereIsAnUnpinnedChat() {
        let recent = BotChatsChoice(mode: .recent, count: 2)
        let laid = BotChatsUnder.rows(for: BotChatsUnder.pick(gatewayA, bot: "bot1", choice: recent), opensMore: true)
        #expect(laid.chats.map(\.session.id) == ["pin", "b1new"])
        #expect(laid.chats.map(\.showsPin) == [true, false])
        let pinned = BotChatsUnder.rows(for: BotChatsUnder.pick(gatewayA, bot: "bot1", choice: BotChatsChoice(mode: .pinned, count: 2)),
                                        opensMore: true)
        #expect(pinned.chats.map(\.first) == [true])
        #expect(laid.chats.map(\.first) == [true, false])
    }

    @Test func lastChatEndsTheLineOnlyWithoutMoreRow() {
        let pinnedOnly = BotChatsChoice(mode: .pinned, count: 2)
        #expect(drawn(pinnedOnly, opensMore: true)[0].last == [false], "\"1 more\" follows, so the chat is not last")
        let noSessions = drawn(pinnedOnly, opensMore: false)
        #expect(noSessions[0].more == 0 && noSessions[0].last == [true], "no Sessions: no \"N more\", the chat ends the line")
    }
}
