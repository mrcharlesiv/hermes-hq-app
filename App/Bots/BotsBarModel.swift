// The Bots bar's filter state (`S/ui-bots/filter-token.ts`, `roster-filters.ts`; `HB/roster-pane-derivation.ts`):
// the Activity choices, what a filter keeps, and the token under the bar. Pure. Show › (Bots / Group Chats) waits for
// group chats on the phone. [filters-only] Filter is always on the bar and holds filters only (owner 2026-11-03): the
// gateway in use is switched from the title (this list shows one gateway at a time).

import Foundation

nonisolated enum BotActivityFilter: String, CaseIterable, Sendable {
    case all, active, recent, older

    var title: String {
        switch self {
        case .all: "Any Time"
        case .active: "Active Now"
        case .recent: "Recently Active"
        case .older: "Older"
        }
    }

    /// `HB/row-helpers.ts` `rosterActivityMatches`: Active Now is a bot working now; Recently Active, a message in the
    /// last 7 days; Older, none.
    func matches(_ bot: Bot, now: Date = Date()) -> Bool {
        switch self {
        case .all: return true
        case .active: return bot.isWorking
        case .recent, .older:
            let recent = bot.lastActive.map { now.timeIntervalSince($0) <= BotsBar.recentWindow } ?? false
            return self == .recent ? recent : !recent
        }
    }
}

/// [manualorder] Filter › Sort By: Recent Activity (the default: pinned, then the newest activity first) or Manual (the
/// owner's order, `BotRowOrder`; a row dragged to a new place picks it, as on the desktop).
nonisolated enum BotSortOrder: String, CaseIterable, Sendable {
    case recent, manual

    var title: String { self == .recent ? "Recent Activity" : "Manual" }
}

/// [bots-groupby] Filter › Group By (tester 2026-11-05: "if I want to quickly sort all bots by activity I can just turn
/// off section groupings"): Sections (the user's sections, then Unassigned) or None (one list, newest activity first).
/// Kept on this device.
nonisolated enum BotGroupBy: String, CaseIterable, Sendable {
    case sections, none

    var title: String { self == .sections ? "Sections" : "None" }

    static let key = "hq.bots.groupBy"
    static var saved: BotGroupBy {
        get { UserDefaults.standard.string(forKey: key).flatMap(BotGroupBy.init(rawValue:)) ?? .sections }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// [pinned-rows] Filter › Pinned Bots (owner 2026-11-08): Faces (up to six faces with their names over the list, the
/// rest under a Pinned header) or Rows (every pin a row like the others at the top of the list, no header, dragged
/// into its own order). Both keep one order of pins (`PinOrder`). Kept on this device.
nonisolated enum BotPinnedLook: String, CaseIterable, Sendable {
    case faces, rows

    var title: String { self == .faces ? "Faces" : "Rows" }
    var subtitle: String { self == .faces ? "Faces and names at the top" : "Rows at the top, like the others" }

    static let key = "hq.bots.pinnedLook"
    static var saved: BotPinnedLook {
        get { UserDefaults.standard.string(forKey: key).flatMap(BotPinnedLook.init(rawValue:)) ?? .faces }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

nonisolated enum BotsBar {
    // [filters-only] No `filterShown` any more: the web's BOT_ROSTER_SEARCH_THRESHOLD (8 bots, a second gateway or a
    // hidden bot) hid Filter, and with it Sort By › Manual, from a short list. Filter is always on the bar now.
    static let recentWindow: TimeInterval = 7 * 24 * 60 * 60

    /// What the token under the bar names; nil when nothing filters.
    static func token(activity: BotActivityFilter) -> String? {
        activity == .all ? nil : activity.title
    }

    /// The rows a search or a filter shows, in list order. A search finds hidden bots too (as before); a filter alone
    /// shows them only while Show Hidden Bots is on.
    static func results(_ bots: [Bot], query: String, activity: BotActivityFilter, showHidden: Bool, now: Date = Date()) -> [Bot] {
        let base = query.isEmpty ? BotList.sorted(bots) : BotList.search(bots, query: query)
        return base.filter { (showHidden || !query.isEmpty || !$0.hidden) && activity.matches($0, now: now) }
    }
}

// MARK: - [all-gateways] D10: one set of view settings for the whole Bots page

/// The Bots page's view settings while All Gateways is on (`AllGatewaysViewSettings`, spec 3x-all-gateways §D10): Show,
/// Activity, Sort By, Group By, Pinned Bots and Chats Under Bots, one set for every gateway's section. Kept as words so a
/// choice this build doesn't know (or a field it lacks) falls back to its default rather than losing the set.
nonisolated struct BotsViewSettings: Codable, Equatable, Sendable {
    var show: String
    var activityWord: String
    var sortWord: String
    var groupByWord: String
    var pinnedWord: String
    var chatsUnderWord: String

    init(kind: BotKindFilter = .all, activity: BotActivityFilter = .all, sort: BotSortOrder = .recent,
         groupBy: BotGroupBy = .sections, pinnedLook: BotPinnedLook = .faces, chatsUnder: BotChatsChoice = .initial) {
        show = kind.rawValue
        activityWord = activity.rawValue
        sortWord = sort.rawValue
        groupByWord = groupBy.rawValue
        pinnedWord = pinnedLook.rawValue
        chatsUnderWord = chatsUnder.stored
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = BotsViewSettings()
        show = try c.decodeIfPresent(String.self, forKey: .show) ?? base.show
        activityWord = try c.decodeIfPresent(String.self, forKey: .activityWord) ?? base.activityWord
        sortWord = try c.decodeIfPresent(String.self, forKey: .sortWord) ?? base.sortWord
        groupByWord = try c.decodeIfPresent(String.self, forKey: .groupByWord) ?? base.groupByWord
        pinnedWord = try c.decodeIfPresent(String.self, forKey: .pinnedWord) ?? base.pinnedWord
        chatsUnderWord = try c.decodeIfPresent(String.self, forKey: .chatsUnderWord) ?? base.chatsUnderWord
    }

    var kind: BotKindFilter {
        get { BotKindFilter(rawValue: show) ?? .all }
        set { show = newValue.rawValue }
    }
    var activity: BotActivityFilter {
        get { BotActivityFilter(rawValue: activityWord) ?? .all }
        set { activityWord = newValue.rawValue }
    }
    /// Sort By › Manual: each gateway's section keeps that gateway's own manual order (D10's one exception).
    var sort: BotSortOrder {
        get { BotSortOrder(rawValue: sortWord) ?? .recent }
        set { sortWord = newValue.rawValue }
    }
    var groupBy: BotGroupBy {
        get { BotGroupBy(rawValue: groupByWord) ?? .sections }
        set { groupByWord = newValue.rawValue }
    }
    var pinnedLook: BotPinnedLook {
        get { BotPinnedLook(rawValue: pinnedWord) ?? .faces }
        set { pinnedWord = newValue.rawValue }
    }
    var chatsUnder: BotChatsChoice {
        get { BotChatsChoice(stored: chatsUnderWord) ?? .initial }
        set { chatsUnderWord = newValue.stored }
    }
}

/// [all-gateways] D10: where the Bots page's view settings are read and written. With All Gateways in effect, the
/// page's one shared set (seeded once from the settings in use, the focused gateway's Sort By among them); otherwise
/// today's places: Show and Activity for this session, Group By, Pinned Bots and Chats Under Bots on this device, Sort
/// By on the gateway's own store (`BotStore.rowsManual`). The Filter menu, the list, the organizer and the unified
/// roster all go through here, so a focus change can't swap the settings underneath them.
@MainActor enum BotsView {
    /// The app model whose mode decides (the Bots list sets it).
    static weak var model: AppModel?
    /// The shared set applies (All Gateways in effect). Tests replace it.
    static var sharing: () -> Bool = { model?.isAllGatewaysActive ?? false }
    /// The page's key in `AllGatewaysView`.
    static let page = "bots"
    static var store: AllGatewaysViewSettings<BotsViewSettings> { AllGatewaysViewSettings(page: Self.page) }

    /// The settings in use before the shared set existed: the session's Show and Activity, this device's Group By,
    /// Pinned Bots and Chats Under Bots, and the focused gateway's Sort By. Read once, when the set is first needed.
    static var seed: () -> BotsViewSettings = {
        BotsViewSettings(kind: BotsFilterMemory.kind, activity: BotsFilterMemory.activity,
                         sort: model?.botStore?.rowsManual == true ? .manual : .recent,
                         groupBy: BotGroupBy.saved, pinnedLook: BotPinnedLook.saved, chatsUnder: BotChatsPrefs.all)
    }

    /// The focused gateway's Sort By is known (its store exists). Before that the seed would read Recent and keep it for
    /// good (a gateway on Manual would lose it), so the set is not saved yet; `shared` answers from the seed meanwhile.
    static var seedReady: () -> Bool = { model?.botStore != nil }

    static var shared: BotsViewSettings {
        if store.stored == nil, !seedReady() { return seed() }
        return store.current(seed: seed)
    }
    static func updateShared(_ change: (inout BotsViewSettings) -> Void) { store.update(seed: seed, change) }

    static var kind: BotKindFilter {
        get { sharing() ? shared.kind : BotsFilterMemory.kind }
        set { if sharing() { updateShared { $0.kind = newValue } } else { BotsFilterMemory.kind = newValue } }
    }

    static var activity: BotActivityFilter {
        get { sharing() ? shared.activity : BotsFilterMemory.activity }
        set { if sharing() { updateShared { $0.activity = newValue } } else { BotsFilterMemory.activity = newValue } }
    }

    static var groupBy: BotGroupBy {
        get { sharing() ? shared.groupBy : BotGroupBy.saved }
        set { if sharing() { updateShared { $0.groupBy = newValue } } else { BotGroupBy.saved = newValue } }
    }

    static var pinnedLook: BotPinnedLook {
        get { sharing() ? shared.pinnedLook : BotPinnedLook.saved }
        set { if sharing() { updateShared { $0.pinnedLook = newValue } } else { BotPinnedLook.saved = newValue } }
    }

    /// Chats Under Bots for every bot (a bot's own choice from its hold menu still wins, `BotChatsPrefs.own`).
    static var chatsUnder: BotChatsChoice {
        get { sharing() ? shared.chatsUnder : BotChatsPrefs.all }
        set {
            guard sharing() else { BotChatsPrefs.all = newValue; return }
            updateShared { $0.chatsUnder = newValue }
            NotificationCenter.default.post(name: BotChatsPrefs.changed, object: nil)   // [mac] the sidebar redraws
        }
    }

    static func chatsChoice(for bot: String, account: String? = nil) -> BotChatsChoice {
        BotChatsPrefs.own(bot, account: account) ?? chatsUnder
    }
    static var chatsInUse: Bool { chatsUnder.mode != .off || BotChatsPrefs.ownInUse }

    /// Sort By from the shared set; nil in one-gateway mode, where each gateway's own store decides.
    static var sharedSort: BotSortOrder? { sharing() ? shared.sort : nil }
    /// Group By from the shared set; nil in one-gateway mode.
    static var sharedGroupBy: BotGroupBy? { sharing() ? shared.groupBy : nil }
}
