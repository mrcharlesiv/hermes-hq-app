// "Bot chats in Sessions" on iPhone and iPad: Off, Mixed in and Own section. Fictional stand-ins only.
import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
struct SessionBotChatsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func bot(_ id: String, minutes: Double?, unread: Bool = false, working: Bool = false, asks: Bool = false) -> Bot {
        var bot = Bot(id: id, name: id.capitalized, role: nil, preview: minutes == nil ? nil : "Last words from \(id)",
                      lastActive: minutes.map { now.addingTimeInterval(-$0 * 60) }, isWorking: working, unread: unread,
                      pinned: false, pinOrder: nil, sectionName: nil, hidden: false,
                      canonicalSessionId: minutes == nil ? nil : "main-\(id)", head: nil)
        if asks { bot.needsInput = .approval }
        return bot
    }

    private func chat(_ id: String, _ profile: String = "otto", minutes: Double, pinned: Bool = false, unread: Bool = false) -> SessionSummary {
        var chat = SessionSummary(id: id, profile: profile, title: "Chat \(id)", preview: nil,
                                  lastActive: now.addingTimeInterval(-minutes * 60), source: "desktop", unread: unread, isRunning: false)
        chat.pinned = pinned
        if unread { chat.status = .unread }
        return chat
    }

    private func input(_ mode: SessionBotChats, bots: [Bot], live: [SessionSummary]? = nil,
                       change: (inout SessionListInput) -> Void = { _ in }) -> SessionListInput {
        var prefs = SessionsViewPrefs()
        prefs.botChats = mode
        var input = SessionListInput(live: live ?? [chat("a", minutes: 5), chat("b", minutes: 60), chat("p", minutes: 90, pinned: true)],
                                     botChats: SessionBotChatRows.rows(bots, mode: mode), prefs: prefs, now: now, calendar: calendar)
        change(&input)
        return input
    }

    private var bots: [Bot] { [bot("otto", minutes: 30, unread: true), bot("ivy", minutes: 1), bot("wren", minutes: nil)] }

    private func botChats(_ rows: [SessionSummary]) -> [SessionSummary] { rows.filter { $0.isBotChat } }

    // MARK: The three choices

    @Test func offIsTheDefaultAndListsNoBotChat() {
        #expect(SessionsViewPrefs().botChats == .off)
        let off = input(.off, bots: bots) { $0.botChats = SessionBotChatRows.rows(self.bots, mode: .mixed) }
        let groups = SessionListPipeline.groups(off)
        #expect(botChats(groups.flatMap(\.sessions)).isEmpty)
        var plain = off
        plain.botChats = []
        #expect(groups == SessionListPipeline.groups(plain))
        #expect(SessionListPipeline.chipCounts(off).isEmpty)
        #expect(SessionBotChatRows.rows(bots, mode: .off).isEmpty)
    }

    @Test func mixedInSortsThemWithTheOtherChatsUnderPinned() throws {
        let groups = SessionListPipeline.groups(input(.mixed, bots: bots))
        #expect(groups.map(\.title) == ["Pinned", "Today", "Older"])
        #expect(groups[1].sessions.map(\.title) == ["Ivy · Bot chat", "Chat a", "Otto · Bot chat", "Chat b"])
        // A bot with no messages yet has a row, last, and no time or preview.
        let empty = try #require(SessionBotChatRows.rows(bots, mode: .mixed).last)
        #expect(empty.lastActive == nil && empty.preview == nil && empty.title == "Wren · Bot chat")
        #expect(groups[1].sessions[0].preview == "Last words from ivy")
    }

    @Test func ownSectionSitsUnderPinnedAndNamesTheBotsAlone() throws {
        let groups = SessionListPipeline.groups(input(.section, bots: bots))
        #expect(groups.map(\.title) == ["Pinned", "Bot chats", "Today"])
        let section = groups[1]
        #expect(section.sessions.map(\.title) == ["Ivy", "Otto", "Wren"])
        #expect(section.total == 3 && section.unread == 1 && !section.collapsed)
        #expect(SessionListPipeline.folds(section))
        #expect(botChats(groups[2].sessions).isEmpty)
    }

    @Test func aClosedSectionKeepsItsCountAndSaysOneIsUnread() throws {
        let groups = SessionListPipeline.groups(input(.section, bots: bots) { $0.collapsedGroups = [SessionBotChatRows.sectionId] })
        let section = try #require(groups.first { $0.id == SessionBotChatRows.sectionId })
        #expect(section.collapsed && section.sessions.isEmpty)
        #expect(section.total == 3 && section.unread == 1)
    }

    @Test func theSectionShowsWithNoOtherChatAndNotAtAllWithNoBot() {
        #expect(SessionListPipeline.groups(input(.section, bots: bots, live: [])).map(\.id) == [SessionBotChatRows.sectionId])
        #expect(SessionListPipeline.groups(input(.section, bots: [bot("wren", minutes: nil)], live: [])).first?.sessions.map(\.title) == ["Wren"])
        #expect(!SessionListPipeline.groups(input(.section, bots: [])).contains { $0.id == SessionBotChatRows.sectionId })
    }

    @Test func workingAndWaitingRiseWhenMixedAndStayPutInTheSection() {
        let busy = [bot("otto", minutes: 3, working: true), bot("ivy", minutes: 2, asks: true)]
        let mixed = SessionListPipeline.groups(input(.mixed, bots: busy))
        #expect(mixed.first { $0.id == SessionListPipeline.triageNeedsId }?.sessions.map(\.profile) == ["ivy"])
        #expect(mixed.first { $0.id == SessionListPipeline.triageWorkingId }?.sessions.map(\.profile) == ["otto"])
        let section = SessionListPipeline.groups(input(.section, bots: busy))
        #expect(section.map(\.id).prefix(2) == ["pinned", SessionBotChatRows.sectionId])
    }

    // MARK: Filters and counts

    @Test func thePillsCountAndListTheSameRowsOnce() {
        for mode in [SessionBotChats.mixed, .section] {
            let live = [chat("a", minutes: 5, unread: true)]
            let counted = input(mode, bots: bots, live: live)
            #expect(SessionListPipeline.chipCounts(counted)[.new] == 2)
            #expect(SessionListPipeline.statusCounts(counted)[.unread] == 2)
            let new = SessionListPipeline.groups(input(mode, bots: bots, live: live) { $0.statusChip = .new })
            #expect(new.count == 1)
            #expect(new.first?.sessions.map(\.title) == ["Chat a", "Otto · Bot chat"])
        }
    }

    @Test func aBotOrStatusFilterNarrowsThemAndAProjectHasNone() {
        for mode in [SessionBotChats.mixed, .section] {
            let one = SessionListPipeline.groups(input(mode, bots: bots) { $0.botFilter = "ivy" })
            #expect(one.flatMap(\.sessions).filter(\.isBotChat).map(\.profile) == ["ivy"])
            let unread = SessionListPipeline.groups(input(mode, bots: bots) { $0.prefs.statusFilter = [.unread] })
            #expect(unread.flatMap(\.sessions).map(\.profile) == ["otto"])
            let projects = SessionListPipeline.groups(input(mode, bots: bots) { $0.prefs.groupBy = .project })
            #expect(botChats(projects.flatMap(\.sessions)).isEmpty)
        }
    }

    @Test func openClawKeepsItsOwnList() {
        for mode in SessionBotChats.allCases {
            let groups = SessionListPipeline.groups(input(mode, bots: bots) { $0.openClaw = true })
            #expect(botChats(groups.flatMap(\.sessions)).isEmpty)
        }
        let nodes = SessionFilterMenuModel.nodes(SessionFilterState(openClaw: true))
        #expect(!nodes.flatMap(\.children).contains { $0.id == "sessions.filter.botchats" })
    }

    // MARK: The setting

    @Test func theFilterMenuOffersTheThreeChoices() throws {
        var state = SessionFilterState()
        func node() throws -> SessionFilterNode {
            try #require(SessionFilterMenuModel.nodes(state).flatMap(\.children).first { $0.id == "sessions.filter.botchats" })
        }
        let first = try node()
        #expect(first.title == "Bot chats in Sessions" && first.subtitle == "Off")
        #expect(first.children.map(\.title) == ["Off", "Mixed in", "Own section"])
        #expect(first.children.filter(\.checked).map(\.title) == ["Off"])
        SessionFilterApply.apply(.botChats(.section), to: &state, homeBot: "default")
        let picked = try node().children.filter(\.checked)
        #expect(picked.map(\.title) == ["Own section"])
        SessionFilterApply.apply(.clear, to: &state, homeBot: "default")
        #expect(state.prefs.botChats == .section)
    }

    @Test func theChoiceIsKeptAndAnUnknownOneReadsAsOff() throws {
        for mode in SessionBotChats.allCases {
            var prefs = SessionsViewPrefs()
            prefs.botChats = mode
            let saved = try JSONEncoder().encode(prefs)
            #expect(try JSONDecoder().decode(SessionsViewPrefs.self, from: saved) == prefs)
        }
        for saved in [#"{"groupBy":"bot"}"#, #"{"groupBy":"bot","botChats":"sideways"}"#] {
            let prefs = try JSONDecoder().decode(SessionsViewPrefs.self, from: Data(saved.utf8))
            #expect(prefs.botChats == .off && prefs.groupBy == .bot)
        }
    }

    // MARK: All Gateways

    @Test func severalGatewaysListEachBotOnce() throws {
        func rows(_ mode: SessionBotChats) -> [AllGatewaysSessions.Row] {
            AllGatewaysSessions.rows(["home", "work"].map { id in
                .init(accountId: id, gatewayTitle: id.capitalized,
                      sessions: [chat("a", minutes: 5)] + SessionBotChatRows.rows([bot("otto", minutes: 30, unread: true)], mode: mode))
            })
        }
        let off = AllGatewaysSessions.sections(rows(.off), now: now, calendar: calendar)
        #expect(off.map(\.title) == ["Earlier today"] && off[0].rows.count == 2)
        let mixed = AllGatewaysSessions.sections(rows(.mixed), botChats: .mixed, now: now, calendar: calendar)
        #expect(mixed.map(\.title) == ["Earlier today"] && mixed[0].rows.count == 4)
        let own = AllGatewaysSessions.sections(rows(.section), botChats: .section, now: now, calendar: calendar)
        #expect(own.map(\.title) == ["Bot chats", "Earlier today"])
        #expect(own[0].rows.map(\.session.title) == ["Otto", "Otto"])
        #expect(Set(own[0].rows.map(\.accountId)) == ["home", "work"])
        #expect(own[1].rows.allSatisfy { !$0.session.isBotChat })
    }

    // MARK: The store

    @Test func theTabBadgeAndMarkAllReadNeverCountThem() async {
        let client = BotsFakeGatewayClient()
        let store = SessionStore(client: client, account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: .fast)
        defer { store.stop() }
        store.setView { $0.botChats = .section }
        store.botChats = SessionBotChatRows.rows(bots, mode: .section)
        #expect(store.unreadCount == 0)
        #expect(botChats(store.liveRows).isEmpty)
        #expect(store.chipCounts[.new] == 1)
        #expect(await store.markAllRead().isEmpty)
        #expect(!client.restCalls.contains { $0.method == "PATCH" })
        // Closed is remembered as every other section's is.
        store.setGroupCollapsed(SessionBotChatRows.sectionId, true)
        #expect(store.listGroups().first { $0.id == SessionBotChatRows.sectionId }?.collapsed == true)
        store.setGroupCollapsed(SessionBotChatRows.sectionId, false)
        #expect(store.listGroups().first { $0.id == SessionBotChatRows.sectionId }?.collapsed == false)
    }

    // MARK: Row actions

    @Test func aBotChatOffersOnlyOpen() {
        @MainActor final class Provider: SessionsServices { var sessionStore: SessionStore? }
        let host = UIViewController()
        let organizer = SessionsOrganizer(host: host, services: TabRecordingServices(), sessionsServices: Provider())
        let nodes = organizer.menuNodes(for: SessionBotChatRows.row(bot("otto", minutes: 3)))
        #expect(nodes.map(\.title) == ["Open Chat"])
    }
}
