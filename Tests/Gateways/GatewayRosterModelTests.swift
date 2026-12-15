// [all-gateways] Milestone 3 unit tests: GatewayRosterBuilder composition, global Pinned disambiguation,
// stable gateway ordering, hidden roll-up, activity-merged rows, and cross-gateway search/filtering.

import Foundation
import Testing
@testable import HermesHQNative

@MainActor
@Suite(.serialized)
struct GatewayRosterModelTests {
    private func makeBot(_ id: String,
                         name: String? = nil,
                         pinned: Bool = false,
                         hidden: Bool = false,
                         unread: Bool = false,
                         working: Bool = false,
                         lastActive: Date? = nil,
                         preview: String? = nil) -> Bot {
        Bot(
            id: id,
            name: name ?? id.capitalized,
            preview: preview,
            lastActive: lastActive,
            isWorking: working,
            unread: unread,
            pinned: pinned,
            hidden: hidden
        )
    }

    private func makeRoom(_ id: String,
                          name: String,
                          pinned: Bool = false,
                          hidden: Bool = false,
                          unread: Bool = false,
                          running: Bool = false,
                          lastAtMs: Double = 0) -> GroupRowModel {
        GroupRowModel(
            id: id,
            name: name,
            image: nil,
            faces: [],
            line: "hello",
            tone: .secondary,
            time: lastAtMs > 0 ? Date(timeIntervalSince1970: lastAtMs / 1000) : nil,
            unread: unread,
            pinned: pinned,
            muted: false,
            memberCount: 2,
            running: running,
            sectionId: nil,
            order: nil,
            pinnedAt: nil,
            lastAt: lastAtMs,
            search: name.lowercased(),
            online: true,
            hidden: hidden
        )
    }

    @Test func buildsGatewayGroupsWithDistinctDuplicateProfilesAndGlobalPinned() {
        let sourceA = GatewayRosterBuilder.Source(
            accountId: "gw-mac",
            title: "Mac Studio",
            hostAndPort: "mac.example.com:9119",
            kind: .standard,
            tone: .online,
            statusLabel: nil,
            isPrimary: true,
            isHydrating: false,
            bots: [
                makeBot("default", name: "Hermes", pinned: true),
                makeBot("otto", name: "Otto"),
                makeBot("secret", name: "Secret", hidden: true),
            ],
            rooms: []
        )
        let sourceB = GatewayRosterBuilder.Source(
            accountId: "gw-cloud",
            title: "Cloud",
            hostAndPort: "cloud.example.com",
            kind: .cloud,
            tone: .pending,
            statusLabel: "Connecting…",
            isPrimary: false,
            isHydrating: false,
            bots: [
                makeBot("default", name: "Hermes", pinned: true),
                makeBot("wren", name: "Wren"),
            ],
            rooms: []
        )

        // Saved order places Cloud first and Mac Studio second.
        let roster = GatewayRosterBuilder.build(sources: [sourceA, sourceB], savedOrder: ["gw-cloud", "gw-mac"])

        #expect(roster.orderedAccountIds == ["gw-cloud", "gw-mac"])
        #expect(roster.pinnedBots.count == 2)
        #expect(roster.pinnedBots[0].displayName == "Hermes · Cloud")
        #expect(roster.pinnedBots[1].displayName == "Hermes · Mac Studio")
        #expect(roster.pinnedBots[0].wireKey != roster.pinnedBots[1].wireKey)

        // Non-pinned non-hidden bots stay under their respective gateway groups without repeating the gateway suffix.
        #expect(roster.gateways[0].meta.title == "Cloud")
        #expect(roster.gateways[0].meta.tone == .pending)
        #expect(roster.gateways[0].meta.statusLabel == "Connecting…")
        #expect(roster.gateways[0].bots.map(\.displayName) == ["Wren"])
        #expect(roster.gateways[0].meta.itemCount == 1)

        #expect(roster.gateways[1].meta.title == "Mac Studio")
        #expect(roster.gateways[1].bots.map(\.displayName) == ["Otto"])
        #expect(roster.gateways[1].meta.itemCount == 1)

        // Hidden bots roll up cleanly at the bottom.
        #expect(roster.hiddenBots.map(\.bot.id) == ["secret"])
    }

    @Test func mergesBotsAndRoomsByRecentActivityInsideGateway() {
        let source = GatewayRosterBuilder.Source(
            accountId: "gw-mac",
            title: "Mac Studio",
            hostAndPort: "mac.example.com",
            kind: .standard,
            tone: .online,
            statusLabel: nil,
            isPrimary: true,
            isHydrating: false,
            bots: [
                makeBot("otto", lastActive: Date(timeIntervalSince1970: 300)),
                makeBot("ivy", lastActive: Date(timeIntervalSince1970: 100)),
            ],
            rooms: [
                makeRoom("room-1", name: "Ops", lastAtMs: 200_000),
            ]
        )
        let roster = GatewayRosterBuilder.build(sources: [source], savedOrder: [])
        let rows = roster.gateways[0].mergedRows()
        #expect(rows == [
            .bot(ScopedBotKey(accountId: "gw-mac", profile: "otto").wireKey),
            .room(ScopedRoomKey(accountId: "gw-mac", roomId: "room-1").wireKey),
            .bot(ScopedBotKey(accountId: "gw-mac", profile: "ivy").wireKey),
        ])
    }

    @Test func sameNameBotsKeepIdentityOnTheRowTileAndDeleteConfirmation() {
        func source(_ id: String, title: String, pinned: Bool = false) -> GatewayRosterBuilder.Source {
            .init(accountId: id, title: title, hostAndPort: "\(id).example.com", kind: .standard, tone: .online,
                  statusLabel: nil, isPrimary: id == "first", isHydrating: false,
                  bots: [makeBot("ivy", name: "Ivy", pinned: pinned, unread: true, preview: "Ready")], rooms: [])
        }
        let sources = [source("first", title: "Work"), source("second", title: "Home", pinned: true)]
        let list = GatewayRosterBuilder.build(sources: sources, savedOrder: [])
        let items = list.gateways.flatMap(\.bots) + list.pinnedBots
        #expect(items.map(\.displayName) == ["Ivy · Work", "Ivy · Home"])
        #expect(items.map(\.actionName) == items.map(\.displayName))
        let speech = items.map { BotList.accessibilityLabel($0.bot, time: "", gatewayTag: $0.gatewayTag) }
        #expect(speech == ["Ivy · Work. Ready. Unread", "Ivy · Home. Ready. Unread. Pinned"])
        #expect(items.allSatisfy { BotExtrasRules.deleteTitle($0.actionName).contains($0.displayName) })
        let twins = GatewayRosterBuilder.build(sources: [source("first", title: "Work"), source("second", title: "Work")],
                                               savedOrder: [], query: "Ivy")
        #expect(twins.searchBots.map(\.displayName) == ["Ivy · Work (first.example.com)", "Ivy · Work (second.example.com)"])
    }

    @Test func searchAndActivityFilterSpanAllGatewaysWithDisambiguation() {
        let sourceA = GatewayRosterBuilder.Source(
            accountId: "gw-mac",
            title: "Mac Studio",
            hostAndPort: "mac.example.com",
            kind: .standard,
            tone: .online,
            statusLabel: nil,
            isPrimary: true,
            isHydrating: false,
            bots: [
                makeBot("otto", name: "Otto", unread: true, preview: "Build passed"),
                makeBot("ivy", name: "Ivy", working: true),
            ],
            rooms: [makeRoom("r1", name: "Launch", running: true)]
        )
        let sourceB = GatewayRosterBuilder.Source(
            accountId: "gw-cloud",
            title: "Cloud",
            hostAndPort: "cloud.example.com",
            kind: .cloud,
            tone: .online,
            statusLabel: nil,
            isPrimary: false,
            isHydrating: false,
            bots: [
                makeBot("otto", name: "Otto", working: true),
            ],
            rooms: []
        )

        // Query matches identically named bots on both gateways with gateway disambiguation.
        let byName = GatewayRosterBuilder.build(sources: [sourceA, sourceB], savedOrder: [], query: "otto")
        #expect(byName.isFiltered)
        #expect(byName.searchBots.map(\.displayName) == ["Otto · Mac Studio", "Otto · Cloud"])

        // Query matching gateway name surfaces that gateway's bots.
        let byGateway = GatewayRosterBuilder.build(sources: [sourceA, sourceB], savedOrder: [], query: "cloud")
        #expect(byGateway.searchBots.map(\.accountId) == ["gw-cloud"])

        // Active activity filter spans both gateways.
        let working = GatewayRosterBuilder.build(sources: [sourceA, sourceB], savedOrder: [], activity: .active)
        #expect(working.searchBots.map(\.bot.id) == ["ivy", "otto"])

        // Kind filter `.groups` returns only rooms.
        let groupsOnly = GatewayRosterBuilder.build(sources: [sourceA, sourceB], savedOrder: [], activity: .active, kind: .groups)
        #expect(groupsOnly.searchBots.isEmpty)
        #expect(groupsOnly.searchRooms.map(\.room.id) == ["r1"])
    }

    // MARK: Recent Activity inside a gateway section (#1254)

    /// The single-gateway list with Sort By › Recent Activity and Group By › None, from the code the Bots list runs:
    /// `BotListLayout.compose` then `.flat`; the one block that holds every bot but the tiles and the hidden.
    private func groupByNone(_ layout: RosterLayout, records: [RosterSectionRecord]) -> [String] {
        let sections = BotListLayout.flat(BotListLayout.compose(layout: layout, records: records), loose: [])
        return sections.first { $0.id == .everything }?.bots.map(\.id) ?? []
    }

    /// The roster rows of a gateway, built the way the app builds them: `RosterBuilder` lays the bots out (user
    /// sections first, then Unassigned) and `layout.flat` is what `AppModel.bots` and a pool context hand over.
    private func flatBots(rowOrder: [String]? = nil) -> (bots: [Bot], singleList: [String]) {
        let work: [String: JSONValue] = ["sectionId": "sec-work", "sectionName": "Work"]
        let rows: [JSONValue] = [
            // Bot A: filed in a section, last message days ago.
            BotsTest.row("bot-a", canonical: BotsTest.session("s1", lastActive: 1_000), meta: work),
            // Bot B: unassigned, chatted with minutes ago.
            BotsTest.row("bot-b", canonical: BotsTest.session("s2", lastActive: 9_000)),
            BotsTest.row("bot-c", canonical: BotsTest.session("s3", lastActive: 8_000)),
            BotsTest.row("bot-d", canonical: BotsTest.session("s4", lastActive: 5_000), meta: work),
        ]
        var input = RosterBuilder.Input(profiles: rows.compactMap { RosterProfile(json: $0) },
                                        sections: [RosterSectionRecord(id: "sec-work", name: "Work")])
        input.rowOrder = rowOrder
        let layout = RosterBuilder.build(input).layout
        return (layout.flat, groupByNone(layout, records: input.sections))
    }

    private func source(_ id: String, bots: [Bot], manual: Bool = false, primary: Bool = false) -> GatewayRosterBuilder.Source {
        .init(accountId: id, title: id, hostAndPort: "\(id).example.com", kind: .standard, tone: .online,
              statusLabel: nil, isPrimary: primary, isHydrating: false, bots: bots, rooms: [], manualOrder: manual)
    }

    @Test func allGatewaysRecentActivityOrdersBotsByLastChatLikeTheSingleList() {
        let (bots, single) = flatBots()
        #expect(single == ["bot-b", "bot-c", "bot-d", "bot-a"])
        // What the app hands over starts with the section's bots: the cause of the wrong order.
        #expect(bots.map(\.id) != single)
        let roster = GatewayRosterBuilder.build(sources: [source("gw-one", bots: bots, primary: true),
                                                         source("gw-two", bots: bots)], savedOrder: [])
        #expect(roster.gateways[0].bots.map(\.bot.id) == single)
        #expect(roster.gateways[1].bots.map(\.bot.id) == single)
    }

    @Test func allGatewaysRecentActivityKeepsRoomsMergedByTime() {
        let (bots, single) = flatBots()
        var src = source("gw-one", bots: bots, primary: true)
        src.rooms = [makeRoom("room-1", name: "Ops", lastAtMs: 6_000_000)]
        let rows = GatewayRosterBuilder.build(sources: [src], savedOrder: []).gateways[0].mergedRows()
        let key = { (id: String) in ScopedListRow.bot(ScopedBotKey(accountId: "gw-one", profile: id).wireKey) }
        #expect(rows == [key(single[0]), key(single[1]), .room(ScopedRoomKey(accountId: "gw-one", roomId: "room-1").wireKey),
                         key(single[2]), key(single[3])])
    }

    @Test func allGatewaysManualOrderIsLeftAlone() {
        let saved = ["bot-a", "bot-d", "bot-c", "bot-b"]
        let (bots, _) = flatBots(rowOrder: saved)
        let roster = GatewayRosterBuilder.build(sources: [source("gw-one", bots: bots, manual: true, primary: true)], savedOrder: [])
        #expect(roster.gateways[0].bots.map(\.bot.id) == bots.map(\.id))
    }

    // MARK: Review items of #1254

    private func botKey(_ gw: String, _ id: String) -> String { ScopedBotKey(accountId: gw, profile: id).wireKey }
    private func roomKey(_ gw: String, _ id: String) -> String { ScopedRoomKey(accountId: gw, roomId: id).wireKey }

    /// Spec 02 §7.2: a bot with no chat yet sorts by when it was made, not at the bottom.
    @Test func allGatewaysBotWithNoChatSortsByCreationTime() {
        let rows: [JSONValue] = [
            BotsTest.row("bot-a", canonical: BotsTest.session("s1", lastActive: 1_000)),
            BotsTest.row("bot-b", canonical: BotsTest.session("s2", lastActive: 9_000)),
            // Bot C: made at 5_000 s, never chatted with.
            BotsTest.row("bot-c", meta: ["created": .number(5_000_000)]),
            // Bot D: no chat and no creation time.
            BotsTest.row("bot-d"),
        ]
        let layout = RosterBuilder.build(.init(profiles: rows.compactMap { RosterProfile(json: $0) })).layout
        let c = layout.flat.first { $0.id == "bot-c" }
        #expect(c?.lastActive == nil)
        #expect(c?.created == Date(timeIntervalSince1970: 5_000))
        #expect(layout.flat.first { $0.id == "bot-d" }?.created == nil)
        let roster = GatewayRosterBuilder.build(sources: [source("gw-one", bots: layout.flat, primary: true)], savedOrder: [])
        #expect(roster.gateways[0].bots.map(\.bot.id) == ["bot-b", "bot-c", "bot-a", "bot-d"])
    }

    @Test func allGatewaysCreationTimeMergesWithRooms() {
        var made = makeBot("bot-c"); made.created = Date(timeIntervalSince1970: 5_000)
        var src = source("gw-one", bots: [made, makeBot("bot-d")], primary: true)
        src.rooms = [makeRoom("room-1", name: "Ops", lastAtMs: 6_000_000), makeRoom("room-2", name: "Dev", lastAtMs: 4_000_000)]
        let rows = GatewayRosterBuilder.build(sources: [src], savedOrder: []).gateways[0].mergedRows()
        #expect(rows == [.room(roomKey("gw-one", "room-1")), .bot(botKey("gw-one", "bot-c")),
                         .room(roomKey("gw-one", "room-2")), .bot(botKey("gw-one", "bot-d"))])
    }

    /// `GroupStore.rows()` hands rooms over in storage order; the merge needs them newest first.
    @Test func allGatewaysRoomsGivenOutOfOrderStillMergeByTime() {
        var src = source("gw-one", bots: [makeBot("bot-a", lastActive: Date(timeIntervalSince1970: 5_000)),
                                          makeBot("bot-b", lastActive: Date(timeIntervalSince1970: 1_000))], primary: true)
        src.rooms = [makeRoom("room-old", name: "Old", lastAtMs: 2_000_000), makeRoom("room-new", name: "New", lastAtMs: 9_000_000)]
        let rows = GatewayRosterBuilder.build(sources: [src], savedOrder: []).gateways[0].mergedRows()
        #expect(rows == [.room(roomKey("gw-one", "room-new")), .bot(botKey("gw-one", "bot-a")),
                         .room(roomKey("gw-one", "room-old")), .bot(botKey("gw-one", "bot-b"))])
    }

    @Test func allGatewaysEqualTimesKeepIncomingOrder() {
        let same = Date(timeIntervalSince1970: 3_000)
        let bots = ["bot-a", "bot-b", "bot-c", "bot-d"].map { id -> Bot in
            var bot = makeBot(id, lastActive: id == "bot-d" ? nil : same)
            bot.created = id == "bot-d" ? same : nil   // bot D has no chat, but was made at the same moment
            return bot
        }
        let roster = GatewayRosterBuilder.build(sources: [source("gw-one", bots: bots, primary: true)], savedOrder: [])
        #expect(roster.gateways[0].bots.map(\.bot.id) == ["bot-a", "bot-b", "bot-c", "bot-d"])
        let reversed = GatewayRosterBuilder.build(sources: [source("gw-one", bots: bots.reversed(), primary: true)], savedOrder: [])
        #expect(reversed.gateways[0].bots.map(\.bot.id) == ["bot-d", "bot-c", "bot-b", "bot-a"])
    }

    @Test func allGatewaysAllTimesMissingKeepIncomingOrder() {
        var bots = ["bot-c", "bot-a", "bot-b"].map { makeBot($0) }
        for i in bots.indices { bots[i].created = nil }
        var src = source("gw-one", bots: bots, primary: true)
        // Rooms with no time either: the storage order is not trusted, names break the tie (as the Groups list does).
        src.rooms = [makeRoom("room-1", name: "Zed"), makeRoom("room-2", name: "Alpha")]
        let group = GatewayRosterBuilder.build(sources: [src], savedOrder: []).gateways[0]
        #expect(group.bots.map(\.bot.id) == ["bot-c", "bot-a", "bot-b"])
        #expect(group.mergedRows() == [.bot(botKey("gw-one", "bot-c")), .bot(botKey("gw-one", "bot-a")),
                                       .bot(botKey("gw-one", "bot-b")), .room(roomKey("gw-one", "room-2")),
                                       .room(roomKey("gw-one", "room-1"))])
    }

    /// Nit: an Activity filter with no search text listed the old flat order.
    @Test func allGatewaysActivityFilterWithNoTextListsByRecency() {
        var made = makeBot("bot-c"); made.created = Date(timeIntervalSince1970: 7_000)
        let bots = [makeBot("bot-a", lastActive: Date(timeIntervalSince1970: 1_000)),
                    makeBot("bot-b", lastActive: Date(timeIntervalSince1970: 9_000)), made]
        let roster = GatewayRosterBuilder.build(sources: [source("gw-one", bots: bots, primary: true)], savedOrder: [],
                                                activity: .all, kind: .all)
        #expect(roster.searchBots.isEmpty)   // no filter: the grouped list is what shows
        let filtered = GatewayRosterBuilder.build(sources: [source("gw-one", bots: bots, primary: true)], savedOrder: [],
                                                  query: "", activity: .older)
        #expect(filtered.searchBots.map(\.bot.id) == ["bot-b", "bot-c", "bot-a"])
        // A typed search keeps its match order.
        let typed = GatewayRosterBuilder.build(sources: [source("gw-one", bots: bots, primary: true)], savedOrder: [], query: "bot")
        #expect(typed.searchBots.map(\.bot.id) == ["bot-a", "bot-b", "bot-c"])
    }

    /// #1254: All Gateways ignored Group By › None and kept the user sections' order. Each gateway section must list
    /// exactly what the single-gateway list lists with Group By › None, including a bot that has no chat yet.
    @Test func allGatewaysMatchesTheSingleListUnderGroupByNone() {
        let work: [String: JSONValue] = ["sectionId": "sec-work", "sectionName": "Work"]
        let play: [String: JSONValue] = ["sectionId": "sec-play", "sectionName": "Play"]
        let rows: [JSONValue] = [
            BotsTest.row("bot-a", canonical: BotsTest.session("s1", lastActive: 1_000), meta: work),
            BotsTest.row("bot-b", canonical: BotsTest.session("s2", lastActive: 4_000), meta: work),
            // The newest bot sits in the LATER user section.
            BotsTest.row("bot-c", canonical: BotsTest.session("s3", lastActive: 9_000), meta: play),
            BotsTest.row("bot-d", canonical: BotsTest.session("s4", lastActive: 6_000)),
            // Made at 5_000 s, no chat.
            BotsTest.row("bot-e", meta: ["created": .number(5_000_000)]),
            BotsTest.row("bot-f"),
        ]
        let records = [RosterSectionRecord(id: "sec-work", name: "Work"), RosterSectionRecord(id: "sec-play", name: "Play")]
        let layout = RosterBuilder.build(RosterBuilder.Input(profiles: rows.compactMap { RosterProfile(json: $0) },
                                                             sections: records)).layout
        let single = groupByNone(layout, records: records)
        #expect(single == ["bot-c", "bot-d", "bot-e", "bot-b", "bot-a", "bot-f"])
        #expect(layout.flat.map(\.id) != single)   // the section blocks' order: the bug
        let roster = GatewayRosterBuilder.build(sources: [source("gw-one", bots: layout.flat, primary: true),
                                                         source("gw-two", bots: layout.flat)], savedOrder: [])
        #expect(roster.gateways[0].bots.map(\.bot.id) == single)
        #expect(roster.gateways[1].bots.map(\.bot.id) == single)
    }
}
