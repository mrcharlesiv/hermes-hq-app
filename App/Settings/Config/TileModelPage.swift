// [tile-models] Settings › Bots & Tools › Tile Model (owner 2026-11-18: "a global setting and then an individual
// override"). The model the tiles' jobs run (Default Model) and the one they fall back to (Fallback Model), each "each
// bot's own" until one is picked with the app's model chooser. Kept per gateway account (`TileModelSettings`, which
// settings sync carries), and put on every tile's job at once (`TileModelSync.reconcileAll`).

import SwiftUI

struct TileModelView: View {
    let router: SettingsRouter
    let accountId: String
    @State private var catalog: ModelCatalogModel
    @State private var chosen: TileModelPick?
    @State private var fallback: TileModelPick?
    @State private var applying = false
    @State private var status: String?
    @State private var statusIsIssue = false
    /// [tiles-v2] Live summary of scheduled tile jobs & estimated daily model runs.
    @State private var activity: TileActivitySummary?
    @State private var togglingAll = false
    @Environment(\.dynamicTypeSize) private var typeSize

    init(router: SettingsRouter, accountId: String) {
        self.router = router
        self.accountId = accountId
        _catalog = State(initialValue: ModelCatalogModel(api: router.gatewaySettings?.settingsAPI))
        let settings = TileModelSettings(accountId: accountId)
        _chosen = State(initialValue: settings.defaultModel)
        _fallback = State(initialValue: settings.fallbackModel)
    }

    private var readOnly: Bool { router.gatewaySettings?.isReadOnlyGateway == true }

    var body: some View {
        List { Group {
            Section { Text("All bots on this gateway").foregroundStyle(Color.hqLabel2) }
            Section {
                choiceRow(String(localized: "Each Bot’s Own Model"), subtitle: nil, selected: chosen == nil, id: "tile-model.default.bots") { setDefault(nil) }
                choiceRow(chosen.map(TileModels.name) ?? String(localized: "Choose a Model…"), subtitle: chosen.map { catalog.providerName($0.provider) },
                          selected: chosen != nil, id: "tile-model.default.pick") { openChooser(fallback: false) }
            } header: { HQSectionLabel { Text("Default Model") } } footer: { HQSectionFooter {
                // Owner 2026-11-18: "I'm using a powerful model for my bots' default, but for quick recurring tasks I'd
                // use a cheaper model." The tiles' model is its own choice, apart from the bots' chat model.
                Text(String(localized: "Separate from your bots’ chat model. A cheaper, faster model usually handles tile updates well.")).accessibilityIdentifier("tile-model.default.footer")
            } }
            Section {
                choiceRow(String(localized: "Each Bot’s Own Fallback"), subtitle: nil, selected: fallback == nil, id: "tile-model.fallback.bots") { setFallback(nil) }
                choiceRow(fallback.map(TileModels.name) ?? String(localized: "Choose a Model…"), subtitle: fallback.map { catalog.providerName($0.provider) },
                          selected: fallback != nil, id: "tile-model.fallback.pick") { openChooser(fallback: true) }
            } header: { HQSectionLabel { Text("Fallback Model") } } footer: { HQSectionFooter {
                Text(Self.localizedFooter(default: chosen, fallback: fallback)).accessibilityIdentifier("tile-model.footer")
            } }
            if let activity, activity.totalJobs > 0 {
                Section {
                    // Uniform 1-line rows in Tile Activity; detail summary lives in the section footer.
                    Text(Self.localizedHeadline(activity))
                        .font(Font.hq(.body, weight: .medium))
                        .foregroundStyle(Color.hqLabel)
                        .hqMacFormRowHeight()
                        .accessibilityIdentifier("tile-model.activity")
                    if !readOnly {
                        let willPause = activity.activeJobs > 0
                        Button {
                            toggleAllUpdates(pause: willPause)
                        } label: {
                            HStack {
                                Label(willPause ? String(localized: "Pause All Tile Updates") : String(localized: "Resume All Tile Updates"),
                                      systemImage: willPause ? "pause.circle" : "play.circle")
                                    .foregroundStyle(Color.hqTint)
                                Spacer()
                                if togglingAll { ProgressView().controlSize(.small) }
                            }
                        }
                        .hqMacFormRowHeight()
                        .disabled(togglingAll)
                        .accessibilityIdentifier("tile-model.toggle-all")
                    }
                } header: { HQSectionLabel { Text("Tile Activity") } } footer: { HQSectionFooter {
                    if let detail = activity.detail {
                        Text(Self.localizedDetail(activity) ?? detail)
                            .foregroundStyle(activity.failingJobs > 0 ? Color.hqRed : Color.hqLabel2)
                    }
                } }
            }
            if applying || status != nil || readOnly {
                Section {
                    if applying {
                        HStack(spacing: dp(10)) { ProgressView(); Text("Updating your tiles…").foregroundStyle(Color.hqLabel2) }
                    } else if readOnly {
                        Text(JobsStore.readOnlyNotice).foregroundStyle(Color.hqLabel2)
                    } else if let status {
                        Text(status).foregroundStyle(statusIsIssue ? Color.hqRed : Color.hqLabel2)
                            .accessibilityIdentifier("tile-model.status")
                    }
                }
            }
        }.hqMacSettingsRowInsets() }
        .settingsList().hqMacSettingsRows()
        .disabled(readOnly)
        .task {
            if catalog.providers.isEmpty { await catalog.load() }
            await loadActivity()
        }
        .accessibilityIdentifier("tile-model.list")
    }

    // MARK: Localized words for the HermesKit tile rules (`TileModels` / `TileActivitySummary` build English
    // strings there; the same lines are said here through the string catalog).

    private static func localizedFooter(default chosen: TileModelPick?, fallback: TileModelPick?) -> String {
        var lines: [String] = []
        if chosen == nil {
            lines.append(String(localized: "Each tile’s job runs its bot’s own model and falls back as that bot does. A tile’s own model (hold the tile › Updates › Model) still wins."))
        } else {
            lines.append(String(localized: "Tiles run this model unless a tile has its own (hold the tile › Updates › Model). A model set on a job by hand or by its bot is kept."))
        }
        if fallback != nil, chosen == nil {
            lines.append(String(localized: "This fallback goes only with a picked model: a tile given its own model falls back to it. Tiles on their bot’s own model use that bot’s fallbacks."))
        }
        if fallback != nil {
            lines.append(String(localized: "The fallback goes with a picked model. Until your gateway’s Hermes can carry a fallback for each job, a tile on a picked model won’t fall back: if its model fails, the update fails."))
        } else if chosen != nil {
            lines.append(String(localized: "A tile on a picked model doesn’t use its bot’s fallbacks: if its model fails, the update fails. Pick a fallback to add one."))
        }
        return lines.joined(separator: "\n\n")
    }

    private static func localizedAppliedWords(changed: Int, failed: [String]) -> String {
        if let first = failed.first {
            let head = failed.count == 1 ? String(localized: "Couldn’t change 1 tile: \(first)")
                : String(localized: "Couldn’t change \(failed.count) tiles: \(first)")
            let done = changed == 0 ? "" : changed == 1 ? String(localized: " 1 other tile was changed.")
                : String(localized: " \(changed) other tiles were changed.")
            return head + done
        }
        switch changed {
        case 0: return String(localized: "No tile’s job needed a change.")
        case 1: return String(localized: "1 tile’s job changed.")
        default: return String(localized: "\(changed) tiles’ jobs changed.")
        }
    }

    private static func localizedHeadline(_ activity: TileActivitySummary) -> String {
        guard activity.totalJobs > 0 else { return String(localized: "No scheduled tiles yet") }
        let activeWord = activity.activeJobs == 1 ? String(localized: "1 active tile")
            : String(localized: "\(activity.activeJobs) active tiles")
        if activity.activeJobs == 0 {
            return activity.pausedJobs == 1 ? String(localized: "1 tile paused")
                : String(localized: "\(activity.pausedJobs) tiles paused")
        }
        if activity.estimatedModelRunsPerDay > 0 {
            return String(localized: "\(activeWord) · ~\(activity.estimatedModelRunsPerDay) model runs/day")
        }
        return activity.scriptJobs == activity.activeJobs
            ? String(localized: "\(activeWord) (scripts only)") : activeWord
    }

    private static func localizedDetail(_ activity: TileActivitySummary) -> String? {
        var parts: [String] = []
        if activity.failingJobs > 0 {
            parts.append(activity.failingJobs == 1 ? String(localized: "1 failing")
                : String(localized: "\(activity.failingJobs) failing"))
        }
        if activity.pausedJobs > 0 && activity.activeJobs > 0 {
            parts.append(String(localized: "\(activity.pausedJobs) paused"))
        }
        if activity.scriptJobs > 0 && activity.scriptJobs < activity.activeJobs {
            parts.append(String(localized: "\(activity.scriptJobs) script-only"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func choiceRow(_ title: String, subtitle: String?, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.play(.selection)
            action()
        } label: {
            let stacked = typeSize.isAccessibilitySize && subtitle != nil
            if stacked {
                HStack(alignment: DeviceWord.isMac ? .firstTextBaseline : .center, spacing: DeviceWord.isMac ? MacForm.radioGap : nil) {
                    HQRadioMark(selected: selected)
                    VStack(alignment: .leading, spacing: dp(2)) {
                        Text(title).foregroundStyle(Color.hqLabel)
                        if let subtitle { Text(subtitle).font(Font.hqDetail).foregroundStyle(Color.hqDetail) }
                    }
                    Spacer()
                    HQCheckMark(selected: selected)
                }
                .hqRowPadding(4)
                .contentShape(Rectangle())
            } else {
                // Uniform 1-line model choice rows: provider sits trailing before the checkmark instead of mixing 1- and 2-line rows.
                HStack(alignment: DeviceWord.isMac ? .firstTextBaseline : .center, spacing: DeviceWord.isMac ? MacForm.radioGap : dp(8)) {
                    HQRadioMark(selected: selected)
                    Text(title)
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 12)
                    if let subtitle {
                        Text(subtitle)
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    HQCheckMark(selected: selected)
                }
                .contentShape(Rectangle())
            }
        }
        .hqMacFormRowHeight()
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .hqRadioRow()
    }

    private func openChooser(fallback isFallback: Bool) {
        let current = isFallback ? fallback : chosen
        let title = isFallback ? String(localized: "Fallback Model") : String(localized: "Default Model")
        let view = ModelChooserView(catalog: catalog, title: title, currentProvider: current?.provider ?? "", currentModel: current?.model ?? "",
                                    note: isFallback ? String(localized: "Tried when a tile’s picked model fails.") : String(localized: "Every tile’s job runs this unless the tile has its own.")) {
            provider, model in
            router.closeChooser()
            let pick = TileModelPick(provider: provider, model: model)
            if isFallback { setFallback(pick) } else { setDefault(pick) }
        }
        router.openChooser(title, view)
    }

    private func setDefault(_ pick: TileModelPick?) {
        guard pick != chosen else { return }
        chosen = pick
        TileModelSettings(accountId: accountId).defaultModel = pick
        apply()
    }

    private func setFallback(_ pick: TileModelPick?) {
        guard pick != fallback else { return }
        fallback = pick
        TileModelSettings(accountId: accountId).fallbackModel = pick
        apply()
    }

    /// Every tile's job, at once.
    private func apply() {
        AppLog.note("settings", "tile model: default \(chosen == nil ? "bots" : "picked"), fallback \(fallback == nil ? "bots" : "picked")")
        NotificationCenter.default.post(name: TileModelSync.changed, object: accountId)
        applying = true
        status = nil
        Task {
            let result = await TileModelSync.shared.reconcileAll(accountId: accountId, client: JobsStore.current?.client)
            applying = false
            status = Self.localizedAppliedWords(changed: result.changed, failed: result.failed)
            statusIsIssue = !result.failed.isEmpty
            if result.failed.isEmpty { Haptics.play(.success) } else { Haptics.play(.error) }
            await loadActivity()
        }
    }

    private func loadActivity() async {
        let pages = ArtifactPins.of(accountId: accountId).pins.filter(\.isPage)
        guard !pages.isEmpty else { activity = nil; return }
        let jobs = await TileUpdates.shared.allJobs(for: pages, accountId: accountId, client: JobsStore.current?.client)
        activity = TileActivitySummary.summarize(jobs)
    }

    private func toggleAllUpdates(pause: Bool) {
        togglingAll = true
        let pages = ArtifactPins.of(accountId: accountId).pins.filter(\.isPage)
        Task {
            _ = await TileUpdates.shared.setAllPaused(pause, pins: pages, accountId: accountId,
                                                      client: JobsStore.current?.client, host: nil)
            togglingAll = false
            await loadActivity()
        }
    }
}
