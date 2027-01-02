import SwiftUI
import WatchKit

// [watch] The bot menu (#1149): a tap on the bot's portrait in its chat opens it. A small portrait, the name, the
// model of the bot's main chat (only the models starred on the iPhone to pick from) and its thinking level. The
// Thinking row turns into the thinking gauge (`WatchThinkingGauge`): its small arc grows into the gauge while the
// rest of the menu fades. Kept compact: the watch's screen is small; only the gauge takes the whole screen.

struct WatchBotMenuView<Portrait: View>: View {
    let store: WatchStore
    let bot: String
    let name: String
    @ViewBuilder let portrait: () -> Portrait

    @State private var phase: WatchBotMenuPhase
    /// The gauge's control while it is open.
    @State private var draft: Int
    /// A change on its way to the gateway, shown at once.
    @State private var pending: WatchChatSettings?
    @State private var failure: String?
    @State private var showingModels = false
    @Namespace private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: WatchStore, bot: String, name: String, @ViewBuilder portrait: @escaping () -> Portrait) {
        self.store = store
        self.bot = bot
        self.name = name
        self.portrait = portrait
        var phase = WatchBotMenuPhase.menu
        let settings = store.chatSettings(for: bot)
        #if DEBUG
        // DEBUG `-WatchDemoScreen thinkingGauge`: the menu opens on its gauge.
        if WatchDemoScreen(arguments: ProcessInfo.processInfo.arguments) == .thinkingGauge, let settings {
            phase = phase.openingGauge(levels: settings.levels)
        }
        #endif
        _phase = State(initialValue: phase)
        _draft = State(initialValue: settings.map { Self.index(of: $0.level, in: $0.levels) } ?? 0)
    }

    private var settings: WatchChatSettings? { pending ?? store.chatSettings(for: bot) }
    private var levels: [String] { settings?.levels ?? [] }
    private var level: String { settings?.level ?? WatchThinking.fallback }
    private var morph: Animation { reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.84) }

    static func index(of level: String, in levels: [String]) -> Int {
        levels.firstIndex(of: WatchThinking.nearest(level, in: levels) ?? level) ?? 0
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if phase == .menu {
                    menu.transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.94)))
                } else {
                    WatchThinkingGauge(levels: levels, index: $draft, namespace: namespace, accept: accept)
                        .transition(.opacity)
                }
            }
            .toolbar {
                if phase == .gauge {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { close() } label: { Image(systemName: "chevron.backward").font(.system(size: 13, weight: .semibold)) }
                            .accessibilityLabel("Back").accessibilityIdentifier("watch.gauge.back")
                    }
                }
            }
            .navigationDestination(isPresented: $showingModels) {
                WatchModelList(models: store.favoriteModels, current: settings?.model, pick: pick)
            }
        }
        .task { await store.loadChatSettings(for: bot) }
    }

    // MARK: Menu

    private var menu: some View {
        ScrollView {
            VStack(spacing: 5) {
                portrait()
                    .accessibilityIdentifier("watch.menu.portrait")
                Text(name)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("watch.menu.name")
                    .padding(.bottom, 2)
                row(title: "Model", value: settings?.model?.name ?? "…", enabled: settings != nil,
                    busy: pending != nil && pending?.model != store.chatSettings(for: bot)?.model, id: "watch.menu.model",
                    action: { showingModels = true }) {
                    Image(systemName: "cpu").font(.system(size: 13, weight: .medium)).foregroundStyle(WatchGaugeColors.accent)
                        .frame(width: 24, height: 24)
                }
                row(title: "Thinking", value: thinkingValue, enabled: !levels.isEmpty,
                    busy: pending != nil && pending?.level != store.chatSettings(for: bot)?.level, id: "watch.menu.thinking",
                    action: open) {
                    WatchGaugeArcView(count: levels.count, progress: WatchGaugeArc(count: levels.count)
                        .fraction(Self.index(of: level, in: levels)), detailed: false, time: nil)
                        .frame(width: 24, height: 24)
                        .matchedGeometryEffect(id: "thinking.arc", in: namespace)
                }
                if let failure {
                    Text(failure)
                        .font(.system(size: 11)).foregroundStyle(.orange)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("watch.menu.failure")
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var thinkingValue: String {
        guard settings != nil else { return "…" }
        return levels.isEmpty ? "Not on this model" : WatchThinking.label(level)
    }

    private func row<Leading: View>(title: String, value: String, enabled: Bool, busy: Bool, id: String,
                                    action: @escaping () -> Void, @ViewBuilder leading: () -> Leading) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                leading()
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                    Text(value).font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                        .foregroundStyle(enabled ? .primary : .secondary)
                }
                Spacer(minLength: 0)
                if busy {
                    ProgressView().controlSize(.mini).frame(width: 14)
                } else if enabled {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(enabled), in: RoundedRectangle(cornerRadius: 13))
        .disabled(!enabled || busy)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(value)")
        .accessibilityIdentifier(id)
    }

    // MARK: Changes

    private func open() {
        guard phase.openingGauge(levels: levels) == .gauge else { return }
        failure = nil
        draft = Self.index(of: level, in: levels)
        withAnimation(morph) { phase = .gauge }
    }

    /// Back without a change.
    private func close() {
        withAnimation(morph) { phase = phase.closingGauge() }
    }

    /// The check: the gauge shrinks back into the Thinking row, showing the new level while it is saved.
    private func accept() {
        guard levels.indices.contains(draft), var next = settings else { return close() }
        let chosen = levels[draft]
        let changed = chosen != level
        WKInterfaceDevice.current().play(changed ? WatchGaugeHaptic.accept.type : .click)
        next.level = chosen
        withAnimation(morph) {
            phase = phase.closingGauge()
            if changed { pending = next }
        }
        if changed { save(next) }
    }

    private func pick(_ model: WatchModelChoice) {
        showingModels = false
        let current = settings ?? WatchChatSettings(model: nil, level: WatchThinking.fallback)
        guard model.key != current.model?.key else { return }
        let next = current.choosing(model)
        pending = next
        save(next)
    }

    private func save(_ next: WatchChatSettings) {
        failure = nil
        Task {
            do {
                try await store.applyChatSettings(next, for: bot)
                withAnimation(.snappy) { pending = nil }
            } catch is CancellationError {
                withAnimation(.snappy) { pending = nil }   // cancelled (the menu went away): nothing to say
            } catch {
                WKInterfaceDevice.current().play(.failure)
                withAnimation(.snappy) {
                    pending = nil
                    failure = (error as? WatchSettingsFailure)?.message ?? WatchSettingsFailure.phoneAway.message
                }
            }
        }
    }
}

/// The models starred on the iPhone; the chat's own model comes first when it isn't one of them.
struct WatchModelList: View {
    let models: [WatchModelChoice]
    let current: WatchModelChoice?
    let pick: (WatchModelChoice) -> Void

    private var rows: [WatchModelChoice] {
        guard let current, !models.contains(where: { $0.key == current.key }) else { return models }
        return [current] + models
    }

    var body: some View {
        List {
            if models.isEmpty {
                Text("Star models in HQ on your iPhone to pick them here.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("watch.models.empty")
            }
            ForEach(rows, id: \.key) { model in
                Button { pick(model) } label: {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(model.name).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                            Text(subtitle(model)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if model.key == current?.key {
                            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                                .foregroundStyle(WatchGaugeColors.accent)
                        }
                    }
                }
                .accessibilityAddTraits(model.key == current?.key ? .isSelected : [])
                .accessibilityIdentifier("watch.model.\(model.id)")
            }
        }
        .environment(\.defaultMinListRowHeight, 34)
        .navigationTitle("Model")
    }

    private func subtitle(_ model: WatchModelChoice) -> String {
        let provider = model.providerName ?? model.provider
        return model.thinks ? provider : provider + " · No thinking"
    }
}
