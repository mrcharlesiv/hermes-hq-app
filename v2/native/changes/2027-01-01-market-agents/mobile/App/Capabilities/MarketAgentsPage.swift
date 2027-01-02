import SwiftUI
import UIKit

/// More, direct search and a pinned tab share this controller and the standard gateway header.
final class MarketAgentsController: ConnectSearchHost<HQScaledRoot<MarketAgentsPage>> {
    let model: MarketAgentsModel

    static func row(_ app: AppModel) -> MoreRow {
        let account = app.account?.id
        return MoreRow(id: "market-agents", title: "Agents", marketplaceDetail: "Ready-made agents from the Hermes Marketplace",
                       symbol: "person.2.fill", image: nil, tile: .systemPink) { [weak app] in
            guard let app, app.account?.id == account, let model = MarketAgentsModel(app: app) else { return nil }
            return MarketAgentsController(model)
        }
    }

    init(_ model: MarketAgentsModel) {
        self.model = model
        super.init(services: model.app, page: .agents, placeholder: hqText("Search agents, tools and authors"),
                   action: hqText("Open first agent")) { input in
            input.onChange = { [weak model, weak input] query in
                model?.query = query
                input?.available = model?.results.first != nil
            }
            input.onSubmit = { [weak model, weak input] query in
                guard let model, model.current, let host = input?.host, model.navigation?.topViewController === host,
                      model.query.trimmingCharacters(in: .whitespacesAndNewlines) == query,
                      let first = model.results.first else { return }
                model.navigation?.pushViewController(Self.detail(first.id, model: model), animated: true)
            }
            return HQScaledRoot(MarketAgentsPage(model: model, input: input))
        }
        title = hqText("Agents")
        navigationItem.largeTitleDisplayMode = .never
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.navigation = navigationController
    }

    static func detail(_ id: String, model: MarketAgentsModel) -> UIViewController {
        let page = UIHostingController(rootView: HQScaledRoot(MarketAgentDetail(id: id, model: model)))
        page.title = hqText("Agent details")
        page.navigationItem.largeTitleDisplayMode = .never
        return page
    }

    static func openLink(_ id: String, services: any AppServices, from host: UIViewController) {
        guard let app = services as? AppModel, let model = MarketAgentsModel(app: app) else {
            LinkOpener.notice(hqText("Connect to a Hermes gateway to browse agents."), from: host)
            return
        }
        let page = detail(id, model: model)
        let nav = UINavigationController(rootViewController: page)
        model.navigation = nav
        let close = UIBarButtonItem.hqClose(action: UIAction { [weak nav] _ in nav?.dismiss(animated: true) })
        close.accessibilityIdentifier = "market-agents.link.close"
        page.navigationItem.hqPlaceClose(close)
        let top = FailureAlert.topmost(host) ?? host
        SheetStyle.apply(nav, from: top)
        top.present(nav, animated: true)
    }
}

struct MarketAgentsPage: View {
    @Bindable var model: MarketAgentsModel
    let input: BotChatInput
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 156

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: dp(16)) {
                if let catalog = model.catalog {
                    filters(catalog)
                    if let reason = model.restriction {
                        Label(reason, systemImage: "info.circle").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    } else if catalog.publicOnly {
                        MarketAgentUpdate(model: model)
                    }
                    if model.loadError != nil || model.mustRefresh { MarketAgentStatus(model: model) }
                    let results = model.results
                    let first = model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : results.first?.id
                    if results.isEmpty {
                        empty(all: catalog.entries.isEmpty)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 340 : cardWidth),
                                                     spacing: dp(12), alignment: .top)], spacing: dp(16)) {
                            ForEach(results) { entry in
                                card(entry, installed: !model.copies(for: entry.id).isEmpty, first: entry.id == first)
                            }
                        }
                    }
                } else { MarketAgentStatus(model: model) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, dp(16)).padding(.bottom, dp(28)).padding(.top, dp(8))
        }
        .background(Color(uiColor: HQPalette.groupedPage))
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: model.results.first?.id, initial: true) { input.available = model.results.first != nil }
        .onChange(of: model.query, initial: true) { input.showSearchResults(for: model.query) }
        .refreshable { await model.refresh() }
        .task { if model.catalog == nil { await model.refresh() } }
        .accessibilityIdentifier("market-agents.page")
    }

    private func filters(_ catalog: MarketAgentCatalog) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: dp(8)) {
                Menu {
                    Picker("Category", selection: $model.category) {
                        Text("All categories").tag(String?.none)
                        ForEach(Set(catalog.entries.map(\.category)).sorted(), id: \.self) { category in
                            Text(hqText(category)).tag(Optional(category))
                        }
                    }
                } label: {
                    MarketplaceChipFace(title: hqText(model.category ?? "Category"), on: model.category != nil, menu: true)
                }.accessibilityIdentifier("market-agents.category")
                Menu {
                    Picker("Publisher", selection: $model.tier) {
                        Text("All publishers").tag(String?.none)
                        ForEach(MarketplaceTier.allCases) { tier in
                            Text(hqText(tier.rawValue.capitalized)).tag(Optional(tier.rawValue))
                        }
                    }
                } label: {
                    MarketplaceChipFace(title: hqText(model.tier?.capitalized ?? "Publisher"), on: model.tier != nil, menu: true)
                }.accessibilityIdentifier("market-agents.tier")
                if !catalog.publicOnly || !catalog.copies.isEmpty {
                    MarketplaceChip(title: hqText("Installed"), on: model.installedOnly) { model.installedOnly.toggle() }
                        .accessibilityIdentifier("market-agents.installed")
                }
            }.frame(minHeight: 44)
        }
    }

    private func empty(all: Bool) -> some View {
        ContentUnavailableView {
            Label(all ? "No agents available" : "No matching agents", systemImage: "person.2")
        } description: {
            if model.installedOnly { Text("Only agents you’ve added on this gateway appear here.") }
        } actions: {
            if all {
                Button("Refresh") { Task { await model.refresh() } }
            } else {
                Button("Clear search and filters") {
                    model.query = ""
                    model.category = nil
                    model.tier = nil
                    model.installedOnly = false
                    input.cancelSearch()
                }
            }
        }
    }

    private func card(_ entry: MarketAgent, installed: Bool, first: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: HQShape.radius(16, .card), style: .continuous)
        return Button {
            let detail = MarketAgentsController.detail(entry.id, model: model)
            model.navigation?.pushViewController(detail, animated: true)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                MarketAgentPortrait(entry: entry)
                VStack(alignment: .leading, spacing: dp(6)) {
                    if installed {
                        Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(Color.hqTint)
                    } else {
                        Text(hqText(entry.category)).foregroundStyle(Color.hqLabel2)
                    }
                    Text(entry.title).font(Font.hq(.headline)).foregroundStyle(Color.hqLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    if !entry.summary.isEmpty {
                        let summary = Text(entry.summary).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                        if size.isAccessibilitySize {
                            summary.fixedSize(horizontal: false, vertical: true)
                        } else {
                            summary.lineLimit(3, reservesSpace: true).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    MarketAgentTier(entry: entry).padding(.top, dp(4))
                }
                .font(Font.hq(.caption, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading).padding(dp(12))
            }
            .background(Color(uiColor: HQPalette.card)).clipShape(shape)
            .overlay { shape.strokeBorder(first ? Color.hqTint : Color(uiColor: MarketplaceHero.edge), lineWidth: first ? 2 : 1) }
            .contentShape(shape)
        }
        .buttonStyle(HQPressStyle(dim: 0.78))
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("market-agents.card." + entry.id)
    }
}

struct MarketAgentTier: View {
    let entry: MarketAgent
    var body: some View {
        Label(entry.tierTitle, systemImage: entry.tier == "official" || entry.tier == "verified"
              ? "checkmark.seal.fill" : "person.2")
            .foregroundStyle(Color.hqLabel)
            .font(Font.hq(.caption, weight: .semibold))
    }
}

struct MarketAgentPortrait: View {
    let entry: MarketAgent
    @State private var image: UIImage?

    var body: some View {
        let hue = [Color.indigo, .teal, .orange, .purple, .blue, .pink][entry.id.utf8.reduce(0) { $0 + Int($1) } % 6]
        Rectangle().fill(hue.opacity(0.12).gradient)
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Circle().fill(hue.opacity(0.18)).padding(.vertical, dp(12))
                        Text(entry.title.prefix(1)).font(Font.hq(.largeTitle, weight: .hqBold)).foregroundStyle(Color.hqLabel)
                    }
                }
            }
            .clipped().accessibilityHidden(true)
            .task(id: entry.portrait) {
                let portrait = await entry.artwork()
                if !Task.isCancelled { image = portrait }
            }
    }
}

struct MarketAgentUpdate: View {
    let model: MarketAgentsModel
    var body: some View {
        HStack(spacing: dp(12)) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Color.hqTint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: dp(4)) {
                Text("Full installs with skills and routines need a newer version of Hermes.")
                    .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                if model.canUpdate {
                    Button("Check for update") { model.checkUpdate() }
                        .buttonStyle(.borderless).font(Font.hq(.subheadline, weight: .semibold))
                        .frame(minHeight: 44).accessibilityIdentifier("market-agents.update")
                }
            }
        }
    }
}

struct MarketAgentStatus: View {
    let model: MarketAgentsModel
    var body: some View {
        if model.loading || (model.catalog == nil && model.loadError == nil && model.current) {
            ProgressView("Loading agents…").frame(maxWidth: .infinity).padding()
        } else {
            VStack(alignment: .leading, spacing: dp(8)) {
                if let message = model.loadError ?? model.restriction {
                    Text(message).foregroundStyle(Color.hqLabel2)
                }
                if model.current {
                    Button("Refresh agents") { Task { await model.refresh() } }.hqButton(.secondary, size: .large)
                }
            }
        }
    }
}
