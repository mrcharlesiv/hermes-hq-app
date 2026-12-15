// [sidebar-usage] Owner 2026-11-28: "make it so that usage bars can show up on the bottom" of the Mac's sidebar. What
// is left on each signed-in plan, cut down to what fits at the sidebar's foot: one clean entry per provider (rolling
// up multi-account pools into a combined average so duplicate accounts never crowd the sidebar or leak account names),
// crisp short provider names, normalized Session/Weekly labels, and zero-polling event-driven refresh intervals.

import Foundation

/// One provider at the sidebar's foot (rolls up multi-account credential pools into one clear summary).
nonisolated struct SidebarUsageRow: Hashable, Sendable, Identifiable {
    var id: String
    /// Crisp short provider name that never truncates on the sidebar or folded rail ("Claude", "Codex", "Nous").
    var title: String
    /// Number of signed-in logins rolled into this row (1 for a single login, 2+ for a credential pool).
    var accountCount: Int
    /// The bars drawn: the provider's tightest allowances, in order.
    var gauges: [UsageGauge]
    /// What a bar can't say ("Rate limited · back in 2h"), shown when there are no bars.
    var note: String?
    /// Every allowance of the provider, for tooltips and VoiceOver.
    var all: [UsageGauge]
    /// [usage-by-account] One of the selected bot's own accounts: highlighted, never the reason a row is shown.
    var isCurrent: Bool = false

    /// The allowance with the least left: the folded rail's ring.
    var tightest: UsageGauge? { all.min { $0.left < $1.left } }

    /// What stands inside the folded rail's ring: the tightest percentage left ("100%", "62%", "0%"), or "!" when
    /// rate-limited with no numeric gauge.
    var ringText: String {
        if let tightest { return SidebarUsage.figure(tightest) }
        return "!"
    }
}

nonisolated enum SidebarUsage {
    /// The most providers listed: the foot is a glance, the popover has the rest.
    static let maxRows = 3
    static let gaugesPerRow = 2

    /// How a bar is coloured, as on the page: under a tenth left warns in red, under a quarter in orange.
    nonisolated enum Level: Sendable { case fine, warning, low }

    static func level(_ gauge: UsageGauge) -> Level { gauge.low ? .low : gauge.warning ? .warning : .fine }

    /// Crisp canonical short provider name for compact UI chrome (never "ChatGPT or Codex Subscription" or
    /// "Anthropic OAuth: Required Extra Usage Credits…").
    static func providerName(slug: String, fallback: String) -> String {
        switch slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "openai-codex", "codex": return "Codex"
        case "anthropic", "claude", "claude-code": return "Claude"
        case "nous", "nous-portal": return "Nous"
        case "openrouter": return "OpenRouter"
        case "openai", "openai-api": return "OpenAI"
        case "gemini", "google", "vertex": return "Gemini"
        case "copilot", "github-copilot", "copilot-acp": return "Copilot"
        case "xai", "xai-oauth": return "Grok"
        case "minimax", "minimax-oauth", "minimax-cn": return "MiniMax"
        case "qwen-oauth", "alibaba": return "Qwen"
        case "kimi-coding", "kimi-coding-cn": return "Kimi"
        case "deepseek": return "DeepSeek"
        case "fireworks": return "Fireworks"
        case "ollama", "ollama-cloud": return "Ollama"
        case "bedrock": return "Bedrock"
        case "cursor": return "Cursor"
        default:
            var name = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = slug.trimmingCharacters(in: .whitespacesAndNewlines) }
            // Strip verbose gateway suffixes so even unknown providers stay concise.
            for suffix in [" Subscription", " Account", " Portal", " OAuth", " Plan"] {
                if name.lowercased().hasSuffix(suffix.lowercased()), name.count > suffix.count {
                    name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return name
        }
    }

    /// Notes that are no news at a glance: the page says them, the foot leaves the plan out.
    static let quietNotes: Set<String> = [UsageLimitsModel.notReported, UsageLimitsModel.refilledNote, "Signed out"]

    /// Other names the gateway and the provider list use for one provider (usage reports `anthropic`, a catalog may say
    /// `claude`).
    private static let sameProvider: [String: [String]] = [
        "openai-codex": ["codex"], "codex": ["openai-codex"],
        "anthropic": ["claude", "claude-code"], "claude": ["anthropic"], "claude-code": ["anthropic"],
        "nous": ["nous-portal"], "nous-portal": ["nous"],
    ]

    /// [provider-off] True when `prefs` switched this usage block's provider off (case-insensitive; a block without a
    /// provider falls back to its id, `openai-codex.2` → `openai-codex`, the way pooled logins are numbered).
    static func isOff(_ block: UsageBlock, _ prefs: ProviderPrefs) -> Bool {
        guard !prefs.offProviders.isEmpty else { return false }
        var names = [block.provider]
        if block.provider.trimmingCharacters(in: .whitespaces).isEmpty {
            names = [block.id, block.id.split(separator: ".").first.map(String.init) ?? ""]
        }
        for name in names where !name.trimmingCharacters(in: .whitespaces).isEmpty {
            let key = ProviderPrefs.providerKey(name)
            if prefs.isOff(key) || (sameProvider[key] ?? []).contains(where: { prefs.isOff($0) }) { return true }
        }
        return false
    }

    /// [provider-off] What the Mac sidebar and its Plan Usage popover show: no provider switched off in Settings ›
    /// Providers. The Usage & Limits page doesn't use this.
    static func shown(_ blocks: [UsageBlock], prefs: ProviderPrefs) -> [UsageBlock] {
        blocks.filter { !isOff($0, prefs) }
    }

    // MARK: [usage-by-account] One block per login, however many bots share it

    /// One catalog read: the gateway (`account`), the bot's profile on it, and the blocks it reported.
    nonisolated struct ScopeBlocks: Sendable {
        var account: String
        var profile: String
        var blocks: [UsageBlock]
        /// When it was read: of one login heard through several bots, the newest numbers stand.
        var at: Date = .distantPast
    }

    /// A login's identity on its gateway: the provider (`claude` and `anthropic` are one) and the block's own account
    /// part (`anthropic.cl-work` -> `cl-work`, `anthropic.plan` -> `plan`, a bare slug -> nothing).
    static func identity(_ block: UsageBlock) -> String {
        let prefix = block.provider.trimmingCharacters(in: .whitespaces).isEmpty
            ? (block.id.split(separator: ".").first.map(String.init) ?? block.id) : block.provider
        let key = ProviderPrefs.providerKey(prefix)
        let main = ([key] + (sameProvider[key] ?? [])).sorted().first ?? key
        var rest = block.id
        if rest.lowercased().hasPrefix(prefix.lowercased() + ".") { rest = String(rest.dropFirst(prefix.count + 1)) }
        else if rest.lowercased() == prefix.lowercased() { rest = "" }
        // A gateway's plan (`anthropic.plan`) or bare-provider block names no login: two bots whose profiles hold
        // different logins both say so, so the plan's name keeps two plans apart (the same login says the same).
        if rest.isEmpty || rest.lowercased() == "plan" { rest += "\u{1E}" + (block.account ?? "").trimmingCharacters(in: .whitespaces) }
        return main + "|" + rest.lowercased()
    }

    /// Every account of every gateway once: the same provider login that several bots (profiles) of one gateway share
    /// is one block (identity is only reliable per gateway, so two gateways' logins stay apart). Order: the scopes'
    /// own, then first seen, so it never depends on which bot or gateway is selected. The selected scope's accounts are
    /// marked `current`; nothing is filtered by it.
    static func union(_ scopes: [ScopeBlocks], selected: (account: String, profile: String)?) -> [UsageBlock] {
        let spansGateways = Set(scopes.map(\.account)).count > 1
        var out: [UsageBlock] = []
        var index: [String: Int] = [:]
        var heard: [Date] = []
        var mine = Set<String>()
        for scope in scopes {
            let isSelected = selected.map { $0.account == scope.account && normalizeProfile($0.profile) == normalizeProfile(scope.profile) } ?? false
            for var block in scope.blocks {
                let key = scope.account + "\u{1F}" + identity(block)
                if isSelected { mine.insert(key) }
                block.current = false
                if spansGateways { block.id = scope.account + "/" + block.id }
                if let at = index[key] {
                    // The read that has numbers, and of those the newest.
                    if !block.gauges.isEmpty, out[at].gauges.isEmpty || scope.at >= heard[at] { out[at] = block; heard[at] = scope.at }
                } else {
                    index[key] = out.count
                    out.append(block)
                    heard.append(scope.at)
                }
            }
        }
        for key in mine { if let at = index[key] { out[at].current = true } }
        return out
    }

    /// The providers to draw, and how many more there are than fit.
    /// Multi-account credential pools for the same provider roll up into ONE clean entry showing combined remaining
    /// capacity across the pool, so duplicate accounts never crowd out other providers or leak account labels in
    /// screenshots. Clicking opens the popover with every individual login in full.
    static func rows(_ blocks: [UsageBlock]) -> (rows: [SidebarUsageRow], more: Int) {
        let kept = blocks.compactMap { block -> (block: UsageBlock, note: String?)? in
            let note = block.notes.first { !quietNotes.contains($0) }
            guard !block.gauges.isEmpty || note != nil else { return nil }
            return (block, note)
        }
        var order: [String] = []
        var grouped: [String: [(block: UsageBlock, note: String?)]] = [:]
        for item in kept {
            let key = item.block.provider.isEmpty ? item.block.id : item.block.provider
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(item)
        }
        let all = order.compactMap { key -> SidebarUsageRow? in
            guard let items = grouped[key], let first = items.first else { return nil }
            let name = providerName(slug: first.block.provider, fallback: first.block.title)
            if items.count == 1 {
                let b = first.block
                return SidebarUsageRow(id: b.provider.isEmpty ? b.id : b.provider, title: name, accountCount: 1,
                                       gauges: tightest(b.gauges), note: first.note, all: b.gauges, isCurrent: b.current)
            }
            return rolledUpPool(id: key, title: name, items: items)
        }
        let ordered = all.filter { !$0.gauges.isEmpty } + all.filter { $0.gauges.isEmpty }
        return (Array(ordered.prefix(maxRows)), max(0, ordered.count - maxRows))
    }

    /// Combines multiple pooled logins of one provider into a single clear summary:
    /// averages remaining % per normalized window across all logins (counting exhausted/rate-limited logins with no
    /// windows as 0% so the combined bar reflects true remaining pool capacity).
    private static func rolledUpPool(id: String, title: String, items: [(block: UsageBlock, note: String?)]) -> SidebarUsageRow {
        var windowOrder: [String] = []
        var sums: [String: Double] = [:]
        var counts: [String: Int] = [:]
        var resets: [String: Date] = [:]
        var resetText: [String: String] = [:]
        var exhaustedWithoutWindows = 0

        for item in items {
            if item.block.gauges.isEmpty {
                exhaustedWithoutWindows += 1
                continue
            }
            var seenInBlock: Set<String> = []
            for g in item.block.gauges {
                let label = shortTitle(g)
                guard seenInBlock.insert(label).inserted else { continue }
                if sums[label] == nil { windowOrder.append(label) }
                sums[label, default: 0] += max(0, min(1, g.left))
                counts[label, default: 0] += 1
                if let at = g.resetsAt {
                    if let current = resets[label] {
                        if at < current { resets[label] = at; resetText[label] = g.reset }
                    } else {
                        resets[label] = at; resetText[label] = g.reset
                    }
                }
            }
        }

        let gauges: [UsageGauge] = windowOrder.enumerated().map { idx, label in
            let totalAccounts = (counts[label] ?? 0) + exhaustedWithoutWindows
            let avg = totalAccounts > 0 ? (sums[label] ?? 0) / Double(totalAccounts) : 0
            return UsageGauge(id: "\(id).pool.\(idx)", title: label, left: avg,
                              reset: resetText[label], resetsAt: resets[label])
        }
        let note = gauges.isEmpty ? items.compactMap(\.note).first : nil
        return SidebarUsageRow(id: id, title: title, accountCount: items.count,
                               gauges: tightest(gauges), note: note, all: gauges, isCurrent: items.contains { $0.block.current })
    }

    /// The `gaugesPerRow` allowances with the least left, kept in the plan's order (the session before the week).
    static func tightest(_ gauges: [UsageGauge]) -> [UsageGauge] {
        guard gauges.count > gaugesPerRow else { return gauges }
        let kept = Set(gauges.enumerated().sorted { ($0.element.left, $0.offset) < ($1.element.left, $1.offset) }
            .prefix(gaugesPerRow).map(\.offset))
        return gauges.enumerated().filter { kept.contains($0.offset) }.map(\.element)
    }

    /// Normalized allowance name so every provider matches cleanly ("Current session" / "Session" → "Session",
    /// "Current week" / "This Week" / "Week" / "Weekly" → "Weekly", "This Month" / "Month" / "Monthly" → "Monthly").
    static func shortTitle(_ gauge: UsageGauge) -> String {
        shortTitle(gauge.title)
    }

    static func shortTitle(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for lead in ["Current ", "This "] where name.lowercased().hasPrefix(lead.lowercased()) {
            name = String(name.dropFirst(lead.count))
        }
        switch name.lowercased() {
        case "session", "5-hour", "5 hour", "5h": return "Session"
        case "week", "weekly": return "Weekly"
        case "month", "monthly": return "Monthly"
        case "day", "today": return "Today"
        case "daily": return "Daily"
        default: return name.prefix(1).uppercased() + name.dropFirst()
        }
    }

    /// "62%": what is left, as the bar's own figure.
    static func figure(_ gauge: UsageGauge) -> String { UsageLimitsModel.percent(gauge.left) }

    /// Under the pointer: the provider and every allowance in full ("Session: 62% left · resets in 2h 14m").
    static func tip(_ row: SidebarUsageRow) -> String {
        let head = row.accountCount > 1 ? "\(row.title) (\(row.accountCount) accounts)" : row.title
        var lines = [head]
        lines += row.all.map { "\(shortTitle($0)): \($0.detail)" }
        if let note = row.note { lines.append(note) }
        if row.accountCount > 1 { lines.append("Click for per-account details") }
        return lines.joined(separator: "\n")
    }

    /// What VoiceOver reads for a plan: "Claude. Session, 62% left, resets in 2h 14m. Weekly, 24% left."
    static func spoken(_ row: SidebarUsageRow) -> String {
        let head = row.accountCount > 1 ? "\(row.title), \(row.accountCount) accounts" : row.title
        var parts = [head]
        parts += row.all.map { [shortTitle($0), $0.leftText, $0.reset].compactMap { $0 }.joined(separator: ", ") }
        if let note = row.note { parts.append(note) }
        return parts.joined(separator: ". ")
    }

    /// Event-driven freshness intervals (zero blind periodic polling):
    /// - `foregroundStaleAfter`: returning to the app catches CLI/mobile usage without firing on quick Alt-Tabs.
    /// - `afterTurnMinimum`: matches Hermes gateway's own 120s usage cache TTL after a chat turn completes.
    /// - `afterTurnDelay`: brief settle pause after `message.complete` so the gateway's post-turn fetch lands first.
    /// - `clickMinimum`: clicking the block refreshes if at least a minute old (popover Refresh always asks).
    static let foregroundStaleAfter: TimeInterval = 300
    static let afterTurnMinimum: TimeInterval = 120
    static let afterTurnDelay: TimeInterval = 3
    static let clickMinimum: TimeInterval = 60
    /// [usage-by-account] A bot's catalog the sweep tried is not tried again for this long (a failed or still-warming
    /// read must not repeat at every focus change); a manual refresh or a finished turn there lifts it.
    static let sweepRetryAfter: TimeInterval = 90

    static func due(last: Date?, now: Date, every: TimeInterval) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= every
    }

    /// Soonest upcoming reset date across all active gauges, so the store can schedule a single exact wake instead
    /// of a repeating timer.
    static func nextReset(in blocks: [UsageBlock], now: Date) -> Date? {
        blocks.flatMap(\.gauges).compactMap(\.resetsAt).filter { $0 > now }.min()
    }

    /// Normalized profile cache key (`""` for default).
    static func normalizeProfile(_ value: String?) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty || trimmed == "default" ? "" : trimmed
    }

    /// True when `row` carries populated allowance data (plan gauges, single-account windows, or at least one pool
    /// account with windows).
    static func hasReportedUsage(_ row: ModelProviderRow) -> Bool {
        guard row.authenticated != false else { return false }
        if let plan = row.plan, !plan.gauges.isEmpty { return true }
        if let accounts = row.usage?.accounts, !accounts.isEmpty {
            return accounts.contains { !$0.windows.isEmpty }
        }
        return !(row.usage?.windows.isEmpty ?? true)
    }

    /// True when a signed-in provider in a catalog has models, yet no populated allowance windows/plan yet (the
    /// gateway's per-profile `account_usage_cache` is cold or >15 min stale and refreshing in the background).
    /// An account-wide live rate limit is never treated as pending (the live cooldown note is more truthful than
    /// carrying forward an older percentage bar).
    static func hasPendingUsage(_ row: ModelProviderRow) -> Bool {
        guard row.authenticated != false, !row.models.isEmpty else { return false }
        if row.limit?.account == true { return false }
        if row.plan != nil { return false }
        if let accounts = row.usage?.accounts, !accounts.isEmpty {
            return accounts.contains { $0.state == .unknown && $0.windows.isEmpty }
        }
        return row.usage?.windows.isEmpty ?? true
    }

    /// True when `incoming` leaves at least one still-signed-in provider without usage that `known` previously showed
    /// with usage (e.g., a cold `model.options` read where Nous is already populated while Codex is still warming).
    static func hasMissingKnownProvider(in incoming: ModelOptions, comparedTo known: ModelOptions?) -> Bool {
        guard let known else { return false }
        let knownSlugs = Set(known.providers.filter(hasReportedUsage).map(\.slug))
        guard !knownSlugs.isEmpty else { return false }
        return incoming.providers.contains { knownSlugs.contains($0.slug) && hasPendingUsage($0) }
    }

    /// Carries forward previously known allowance gauges for providers that are STILL signed in on `incoming` yet
    /// temporarily lack usage windows while the gateway's background fetch runs:
    /// - `sameProfile`: this bot's own last settled snapshot — preserved whenever the provider is still signed in and
    ///   came back without windows (protects against gateway's 15-min cache expiry or transient upstream hiccups).
    /// - `displayed`: what the sidebar is currently drawing (e.g. the previous bot's snapshot) — ONLY carried forward
    ///   while `isProvisional` is true (between `first` and the follow-up `again` read), so switching to a cold bot
    ///   never drops Codex for a few seconds and shifts the layout, while still settling honestly if that bot never
    ///   reports usage after the follow-up.
    static func stabilized(
        incoming: ModelOptions,
        sameProfile: ModelOptions?,
        displayed: ModelOptions?,
        isProvisional: Bool
    ) -> ModelOptions {
        var result = incoming
        for index in result.providers.indices {
            var row = result.providers[index]
            guard hasPendingUsage(row) else { continue }
            let own = sameProfile?.providers.first { $0.slug == row.slug && hasReportedUsage($0) }
            let cross = isProvisional ? displayed?.providers.first { $0.slug == row.slug && hasReportedUsage($0) } : nil
            guard let fallback = own ?? cross else { continue }

            if var usage = row.usage, var accounts = usage.accounts, !accounts.isEmpty {
                if let prevAccounts = fallback.usage?.accounts {
                    let byId = Dictionary(prevAccounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    for i in accounts.indices where accounts[i].state == .unknown && accounts[i].windows.isEmpty {
                        if let prev = byId[accounts[i].id], !prev.windows.isEmpty {
                            var updated = prev
                            if !accounts[i].label.isEmpty { updated.label = accounts[i].label }
                            accounts[i] = updated
                        }
                    }
                }
                if accounts.contains(where: { !$0.windows.isEmpty }) {
                    usage.accounts = accounts
                    row.usage = usage
                } else if isProvisional {
                    if let plan = fallback.plan, !plan.gauges.isEmpty { row.plan = plan }
                    if let prevUsage = fallback.usage { row.usage = prevUsage }
                }
            } else {
                if let plan = fallback.plan, !plan.gauges.isEmpty {
                    row.plan = plan
                    if let usage = fallback.usage { row.usage = usage }
                } else if let usage = fallback.usage {
                    row.usage = usage
                }
            }
            result.providers[index] = row
        }
        return result
    }
}

/// Platform-agnostic state machine backing `SidebarUsageStore` on Mac Catalyst so profile switching, caching,
/// `ModelCatalogCache` piggybacking, and gateway warm-up retries are directly testable in `HermesHQNativeTests`.
@MainActor
final class SidebarUsageEngine {
    enum RefreshReason: Sendable {
        case initial
        case foreground
        case afterTurn
        case click
        case manual
    }

    private struct ProfileSnapshot {
        var options: ModelOptions
        var askedAt: Date
        var updatedAt: Date
    }

    var now: () -> Date = { Date() }
    var sleep: (Duration) async -> Void = { duration in try? await Task.sleep(for: duration) }
    var followUpDelay: Duration = .seconds(4)
    var afterTurnDelay: Duration = .seconds(SidebarUsage.afterTurnDelay)
    var isShown: () -> Bool = { true }
    var isAppActive: () -> Bool = { true }
    var currentAccount: () -> String? = { nil }
    var cachedCatalog: (_ account: String, _ normalizedProfile: String) -> ModelOptions? = { _, _ in nil }
    /// [usage-by-account] Every bot (profile) of every gateway the block covers, in a fixed order. nil: only what was
    /// read so far (a test, or a build without the gateways' list).
    var scopes: (() -> [(account: String, profile: String)])?
    /// The catalog reader of one gateway (nil: not connected).
    var fetcherFor: ((_ account: String) -> ((_ profile: String?) async throws -> ModelOptions)?)?
    /// [provider-off] The providers one gateway's owner switched off (each gateway keeps its own list).
    var prefsFor: (_ account: String) -> ProviderPrefs = { _ in ProviderPrefs() }

    /// Draws again: Settings › Providers switched a provider on or off.
    func prefsChanged() { rebuild() }
    /// Draws again: the set of gateways the block covers changed (All Gateways on or off).
    func scopesChanged() { rebuild() }
    /// Dynamic gateway fetcher provider (returns `nil` while signed out). Defaults to `fetchCatalog`.
    var fetcher: (() -> ((_ profile: String?) async throws -> ModelOptions)?)?
    var fetchCatalog: ((_ profile: String?) async throws -> ModelOptions)?
    var onChange: () -> Void = {}
    var onLog: (String) -> Void = { _ in }

    private func activeFetcher() -> ((_ profile: String?) async throws -> ModelOptions)? {
        if let fetcher { return fetcher() }
        return fetchCatalog
    }

    private var options: ModelOptions?
    private var account: String?
    private(set) var activeProfile: String?
    private var lastAsked: Date?
    /// Settled snapshots per normalized profile (`""` for default). Provisional cold reads never overwrite this cache.
    private var cacheByProfile: [String: ProfileSnapshot] = [:]   // keyed by `scope(account, profile)`
    private var scopeOrder: [String] = []
    private var sweeping: Task<Void, Never>?
    private var sweepToken = 0
    private var triedAt: [String: Date] = [:]
    private var otherTurnSweep: Task<Void, Never>?
    private var visible = true
    private var reading: Task<Void, Never>?
    private var pendingTurnRefresh: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?
    private var generation = 0
    private(set) var blocks: [UsageBlock] = []
    private(set) var updatedAt: Date?
    private(set) var isRefreshing = false

    var rows: (rows: [SidebarUsageRow], more: Int) { SidebarUsage.rows(blocks) }
    var profileKey: String { SidebarUsage.normalizeProfile(activeProfile) }
    /// The gateway the selected bot belongs to.
    private(set) var selectedAccount: String?

    private static func scope(_ account: String?, _ profile: String) -> String { (account ?? "") + "\u{1F}" + SidebarUsage.normalizeProfile(profile) }
    private static func parts(_ scope: String) -> (account: String, profile: String) {
        let pieces = scope.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return (pieces.first ?? "", pieces.count > 1 ? pieces[1] : "")
    }
    private var selectedScope: String { Self.scope(selectedAccount, profileKey) }

    func waitForIdle() async {
        await reading?.value
        await sweeping?.value
    }

    @discardableResult
    private func syncAccount() -> String? {
        let id = currentAccount()
        if id != account {
            account = id
            if id == nil { forget() }   // signed out; another gateway's focus changes nothing that is shown
        }
        return id
    }

    func setVisible(_ isVisible: Bool) {
        guard isVisible != visible else { return }
        visible = isVisible
        if isVisible {
            refresh(reason: .foreground)
        } else {
            pendingTurnRefresh?.cancel()
            pendingTurnRefresh = nil
        }
    }

    func setProfile(_ profile: String?) {
        let nextKey = SidebarUsage.normalizeProfile(profile)
        let nextAccount = syncAccount()
        guard Self.scope(nextAccount, nextKey) != selectedScope else { return }
        selectedAccount = nextAccount
        activeProfile = nextKey.isEmpty ? nil : nextKey
        pendingTurnRefresh?.cancel()
        pendingTurnRefresh = nil
        reading?.cancel()
        reading = nil
        isRefreshing = false
        generation += 1

        // 1. Reuse our settled in-memory snapshot for this profile if we already loaded it.
        if let snap = cacheByProfile[selectedScope] {
            options = snap.options
            lastAsked = snap.askedAt
            updatedAt = snap.updatedAt
            show(snap.options)
            scheduleNextReset()
            refresh(reason: .foreground)
            return
        }

        // 2. Otherwise piggyback on ModelCatalogCache if a chat under this bot already read a complete `model.options`.
        if let acc = selectedAccount, let cached = cachedCatalog(acc, nextKey) {
            let complete = adoptExternalCatalog(cached, forScope: selectedScope, scheduleFollowUpIfIncomplete: false)
            if complete { return }
            // Incomplete cached copy (e.g. Nous present, Codex still cold): we kept Codex stabilized on screen;
            // still refresh immediately because this cache entry may predate any active gateway warm-up.
        }

        // 3. First time seeing this profile (or incomplete external cache): load once while keeping current bars stable.
        lastAsked = nil
        refresh(reason: .initial)
    }

    func catalogStored(account acc: String?, profile prof: String?, loaded: ModelOptions) {
        guard isShown(), let acc else { return }
        _ = syncAccount()
        // [usage-by-account] Any gateway's read counts: the block holds every account, not the focused one's.
        _ = adoptExternalCatalog(loaded, forScope: Self.scope(acc, SidebarUsage.normalizeProfile(prof)), scheduleFollowUpIfIncomplete: true)
    }

    /// Applies an externally-fetched catalog (`ModelCatalogCache.didStore` or sibling lookup).
    /// Returns `true` when the catalog settled cleanly (no follow-up read needed).
    @discardableResult
    private func adoptExternalCatalog(
        _ loaded: ModelOptions,
        forScope key: String,
        scheduleFollowUpIfIncomplete: Bool
    ) -> Bool {
        let ts = now()
        let existingOwn = cacheByProfile[key]?.options
        let isActive = key == selectedScope
        let displayed = isActive ? options : nil
        let missingKnown = SidebarUsage.hasMissingKnownProvider(in: loaded, comparedTo: existingOwn ?? displayed)
        let needsFollowUp = missingKnown || (existingOwn == nil && UsageLimitsModel.worthAskingAgain(loaded))

        let merged = SidebarUsage.stabilized(
            incoming: loaded,
            sameProfile: existingOwn,
            displayed: displayed,
            isProvisional: needsFollowUp
        )

        if !needsFollowUp {
            remember(merged, scope: key, at: ts)
        } else if cacheByProfile[key] == nil {
            remember(merged, scope: key, at: .distantPast)   // something to show; the next sweep asks again
        }

        guard isActive else { rebuild(); return !needsFollowUp }
        options = merged
        if !needsFollowUp {
            lastAsked = ts
            updatedAt = ts
        } else if updatedAt == nil {
            updatedAt = ts
        }
        show(merged)
        scheduleNextReset()

        if scheduleFollowUpIfIncomplete, needsFollowUp, reading == nil {
            startFollowUpOnly(forScope: key)
        }
        return !needsFollowUp
    }

    func turnCompleted(account acc: String?, profile prof: String?) {
        guard isShown(), visible else { return }
        guard isAppActive() else { return }
        // [usage-by-account] A turn on another bot or gateway ages that account's numbers; the selected one reads again.
        let turnScope = acc == nil && prof == nil ? selectedScope : Self.scope(acc ?? selectedAccount ?? account, prof ?? profileKey)
        if turnScope != selectedScope {
            cacheByProfile[turnScope]?.askedAt = .distantPast
            triedAt[turnScope] = nil
            otherTurnSweep?.cancel()   // a burst of turns elsewhere is one sweep
            otherTurnSweep = Task { [weak self] in
                guard let self else { return }
                await self.sleep(self.afterTurnDelay)
                guard !Task.isCancelled else { return }
                self.sweepOthers()
            }
            return
        }
        pendingTurnRefresh?.cancel()
        pendingTurnRefresh = Task { [weak self] in
            guard let self else { return }
            await self.sleep(self.afterTurnDelay)
            guard !Task.isCancelled else { return }
            self.pendingTurnRefresh = nil
            self.refresh(reason: .afterTurn)
        }
    }

    func refresh(reason: RefreshReason = .foreground) {
        guard isShown() else { return }
        if !visible, reason != .click, reason != .manual { return }
        guard activeFetcher() != nil || fetcherFor != nil else { forget(); return }
        let id = syncAccount()
        if selectedAccount == nil { selectedAccount = id }
        guard let fetch = (selectedAccount.flatMap { fetcherFor?($0) }) ?? activeFetcher() else { forget(); return }
        sweepOthers(force: reason == .manual)
        if reason != .manual, reason != .afterTurn, lastAsked == nil, let id = selectedAccount ?? id,
           let cached = cachedCatalog(id, profileKey) {
            if adoptExternalCatalog(cached, forScope: selectedScope, scheduleFollowUpIfIncomplete: false) {
                return
            }
        }
        guard reading == nil else { return }
        let ts = now()
        let interval: TimeInterval = switch reason {
        case .initial: SidebarUsage.foregroundStaleAfter
        case .foreground: SidebarUsage.foregroundStaleAfter
        case .afterTurn: SidebarUsage.afterTurnMinimum
        case .click: SidebarUsage.clickMinimum
        case .manual: 0
        }
        if interval > 0, !SidebarUsage.due(last: lastAsked, now: ts, every: interval) { return }
        lastAsked = ts
        generation += 1
        let mine = generation
        let targetProfile = activeProfile
        let targetKey = selectedScope
        isRefreshing = true
        onChange()
        reading = Task { [weak self] in
            defer {
                if let self, self.generation == mine {
                    self.reading = nil
                    if self.isRefreshing {
                        self.isRefreshing = false
                        self.onChange()
                    }
                }
            }
            let first: ModelOptions
            do { first = try await fetch(targetProfile) } catch {
                self?.onLog("sidebar usage: the catalog read failed (\(error))")
                return
            }
            guard !Task.isCancelled, let self, self.generation == mine else { return }
            let worthRetry = UsageLimitsModel.worthAskingAgain(first)
            self.heard(first, forScope: targetKey, read: mine, settled: !worthRetry)
            guard worthRetry else { return }
            await self.sleep(self.followUpDelay)
            guard !Task.isCancelled, self.generation == mine else { return }
            guard let again = try? await fetch(targetProfile) else { return }
            guard !Task.isCancelled, self.generation == mine else { return }
            self.heard(again, forScope: targetKey, read: mine, settled: true)
        }
    }

    /// Waits one follow-up interval after an external `model.options` read already kicked off the gateway's
    /// background usage fetch, then reads once to settle any providers that were still warming.
    private func startFollowUpOnly(forScope targetKey: String) {
        guard isShown(), visible, let fetch = (selectedAccount.flatMap { fetcherFor?($0) }) ?? activeFetcher(), reading == nil else { return }
        generation += 1
        let mine = generation
        let targetProfile = activeProfile
        isRefreshing = true
        onChange()
        reading = Task { [weak self] in
            defer {
                if let self, self.generation == mine {
                    self.reading = nil
                    if self.isRefreshing {
                        self.isRefreshing = false
                        self.onChange()
                    }
                }
            }
            guard let self else { return }
            await self.sleep(self.followUpDelay)
            guard !Task.isCancelled, self.generation == mine else { return }
            guard let again = try? await fetch(targetProfile) else { return }
            guard !Task.isCancelled, self.generation == mine else { return }
            self.heard(again, forScope: targetKey, read: mine, settled: true)
        }
    }

    // MARK: [usage-by-account] The other bots' and gateways' accounts

    /// Reads the catalogs of every other bot of every gateway that has none yet or an old one, one after the other, so
    /// the block holds each account whichever bot is selected. Not cancelled by a change of the selected bot.
    func sweepOthers(force: Bool = false) {
        guard isShown(), visible, let scopes, let fetcherFor, sweeping == nil else { return }
        let ts = now()
        let due = scopes().compactMap { item -> (key: String, account: String, profile: String)? in
            let key = Self.scope(item.account, item.profile)
            guard key != selectedScope else { return nil }
            if !force, let snap = cacheByProfile[key], !SidebarUsage.due(last: snap.askedAt, now: ts, every: SidebarUsage.foregroundStaleAfter) { return nil }
            if !force, let tried = triedAt[key], ts.timeIntervalSince(tried) < SidebarUsage.sweepRetryAfter { return nil }
            return (key, item.account, SidebarUsage.normalizeProfile(item.profile))
        }
        guard !due.isEmpty else { return }
        sweepToken += 1
        let token = sweepToken
        sweeping = Task { [weak self] in
            guard let self else { return }
            for item in due {
                guard !Task.isCancelled else { break }
                guard let fetch = fetcherFor(item.account) else { continue }
                self.triedAt[item.key] = self.now()
                let profile: String? = item.profile.isEmpty ? nil : item.profile
                let first: ModelOptions
                do { first = try await fetch(profile) } catch {
                    self.onLog("sidebar usage: a catalog read failed (\(error))")
                    continue
                }
                guard !Task.isCancelled, item.key != self.selectedScope else { continue }
                let retry = UsageLimitsModel.worthAskingAgain(first)
                self.settle(first, scope: item.key, settled: !retry)
                guard retry else { continue }
                await self.sleep(self.followUpDelay)
                guard !Task.isCancelled, item.key != self.selectedScope, let again = try? await fetch(profile) else { continue }
                self.settle(again, scope: item.key, settled: true)
            }
            if self.sweepToken == token { self.sweeping = nil }   // not a newer sweep's slot (after forget())
        }
    }

    private func settle(_ incoming: ModelOptions, scope key: String, settled: Bool) {
        let merged = SidebarUsage.stabilized(incoming: incoming, sameProfile: cacheByProfile[key]?.options, displayed: nil, isProvisional: false)
        remember(merged, scope: key, at: settled ? now() : .distantPast)
        rebuild()
        scheduleNextReset()
    }

    private func remember(_ options: ModelOptions, scope key: String, at ts: Date) {
        cacheByProfile[key] = ProfileSnapshot(options: options, askedAt: ts, updatedAt: ts)
        if !scopeOrder.contains(key) { scopeOrder.append(key) }
    }

    /// Every account of every gateway, once; the selected bot's are marked (`SidebarUsage.union`).
    private func rebuild() {
        let ts = now()
        var order = scopes?().map { Self.scope($0.account, $0.profile) } ?? scopeOrder
        if !order.contains(selectedScope), options != nil || cacheByProfile[selectedScope] != nil { order.append(selectedScope) }
        let parts = order.compactMap { key -> SidebarUsage.ScopeBlocks? in
            let own = key == selectedScope ? (options ?? cacheByProfile[key]?.options) : cacheByProfile[key]?.options
            guard let own else { return nil }
            let at = Self.parts(key)
            let readAt = key == selectedScope ? max(updatedAt ?? .distantPast, cacheByProfile[key]?.updatedAt ?? .distantPast) : (cacheByProfile[key]?.updatedAt ?? .distantPast)
            return SidebarUsage.ScopeBlocks(account: at.account, profile: at.profile, blocks: SidebarUsage.shown(UsageLimitsModel.blocks(own, currentProvider: "", now: ts), prefs: prefsFor(at.account)), at: readAt)
        }
        let next = SidebarUsage.union(parts, selected: (selectedAccount ?? "", profileKey))
        let changed = next != blocks
        blocks = next
        if changed || isRefreshing == false { onChange() }
    }

    private func scheduleNextReset() {
        resetTask?.cancel()
        resetTask = nil
        let ts = now()
        guard isShown(), let next = SidebarUsage.nextReset(in: blocks, now: ts) else { return }
        let delay = max(2, next.timeIntervalSince(ts) + 2)
        guard delay <= 86_400 else { return }
        resetTask = Task { [weak self] in
            guard let self else { return }
            await self.sleep(.seconds(delay))
            guard !Task.isCancelled else { return }
            self.resetTask = nil
            self.rebuild()
            self.scheduleNextReset()
            if self.visible, self.isAppActive() {
                self.refresh(reason: .click)
            }
        }
    }

    private func heard(_ incoming: ModelOptions, forScope key: String, read: Int, settled: Bool) {
        guard read == generation else { return }
        let ts = now()
        let existingOwn = cacheByProfile[key]?.options
        let merged = SidebarUsage.stabilized(
            incoming: incoming,
            sameProfile: existingOwn,
            displayed: settled ? nil : options,
            isProvisional: !settled
        )
        if settled {
            remember(merged, scope: key, at: ts)
            lastAsked = ts
            isRefreshing = false
        }
        options = merged
        updatedAt = ts
        show(merged)
        scheduleNextReset()
        let signedIn = merged.providers.filter { $0.authenticated != false }.count
        onLog("sidebar usage: \(signedIn) signed-in providers, \(blocks.count) report a plan, \(rows.rows.count) at the foot")
    }

    private func show(_ options: ModelOptions) { rebuild() }

    func forget() {
        generation += 1
        reading?.cancel()
        reading = nil
        pendingTurnRefresh?.cancel()
        pendingTurnRefresh = nil
        resetTask?.cancel()
        resetTask = nil
        sweeping?.cancel()
        sweeping = nil
        otherTurnSweep?.cancel()
        otherTurnSweep = nil
        triedAt = [:]
        options = nil
        cacheByProfile = [:]
        scopeOrder = []
        lastAsked = nil
        updatedAt = nil
        isRefreshing = false
        guard !blocks.isEmpty else { return }
        blocks = []
        onChange()
    }
}
