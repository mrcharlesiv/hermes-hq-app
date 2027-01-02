import Foundation
import Observation
import UIKit

@MainActor @Observable final class MarketAgentsModel {
    let app: AppModel
    let client: any GatewayClient
    private let releases: MarketAgentInstructions?
    private(set) var instructions: String?
    private var reviewID = UUID()
    private(set) var basicBots: [MarketAgentCopy] = []
    private(set) var catalog: MarketAgentCatalog?
    private(set) var loading = false
    private(set) var loadError: String?
    private(set) var saving = false
    private(set) var review: MarketAgent?
    private(set) var added: MarketAgentCopy?
    private(set) var warnings: [String] = []
    private(set) var mustRefresh = false
    var failure: String?
    var name = ""
    var query = ""
    var category: String?
    var tier: String?
    var installedOnly = false
    weak var navigation: UINavigationController?

    init?(app: AppModel, releases: MarketAgentInstructions? = .published) {
        guard let client = app.gateway, app.account?.id == client.account.id,
              !client.account.isOpenClaw, !client.account.isHQ else { return nil }
        self.app = app
        self.client = client
        self.releases = releases
    }

    var current: Bool {
        app.account?.id == client.account.id && app.gateway === client && !client.isShutDown
    }

    var restriction: String? {
        if !current { return hqText("The gateway changed. Reopen Agents to continue.") }
        if app.readOnlyGateway || client.account.locallyReadOnly || catalog?.writable == false
            || !client.capabilities.contains(.profileConfigure) {
            return hqText("This gateway is read-only. You can browse agents here.")
        }
        if client.connectionState != .ready { return hqText("Reconnect to your gateway to add agents.") }
        if mustRefresh { return hqText("Refresh the catalog before adding another agent.") }
        return nil
    }

    var instructionsOnly: Bool { catalog?.publicOnly == true }
    var canUpdate: Bool {
        instructionsOnly && restriction == nil && !CloudGatewayFlow.isCloud(client.account.baseURL)
            && !loading && !saving && review == nil
    }

    func checkUpdate() {
        guard canUpdate, let host = navigation?.topViewController else { return }
        HermesUpdateCenter.shared.update(client.account, from: host) { [weak self] in
            Task { await self?.refresh() }
        }
    }

    var results: [MarketAgent] {
        guard let catalog else { return [] }
        let installed = Set(catalog.copies.map(\.catalogID))
        return catalog.entries.filter {
            (!installedOnly || installed.contains($0.id)) && (category == nil || category == $0.category)
                && (tier == nil || tier == $0.tier) && $0.matches(query)
        }.sorted { ($0.featured ?? Int.max) < ($1.featured ?? Int.max) }
    }

    func copies(for id: String) -> [MarketAgentCopy] {
        catalog?.copies.filter { $0.catalogID == id } ?? []
    }

    func canReview(_ entry: MarketAgent) -> Bool {
        restriction == nil && entry.reviewed && (!instructionsOnly || releases?.release(for: entry) != nil)
            && catalog?.recalledIDs.contains(entry.id) == false
    }

    func refresh(feed: @Sendable () async throws -> JSONValue = MarketAgentAssets.feed) async {
        guard current, !loading, !saving, review == nil else { return }
        loading = true
        defer { loading = false }
        do {
            let fresh = try await MarketAgentCatalog.load(client, feed: feed)
            guard current, !Task.isCancelled else { return }
            catalog = fresh
            loadError = nil
            mustRefresh = false
        } catch {
            guard current, !Task.isCancelled else { return }
            loadError = PagesREST.reason(error)
            mustRefresh = true
        }
    }

    private var taken: Set<String> {
        Set(app.bots.map(\.id) + (catalog?.copies.map(\.name) ?? []) + basicBots.map(\.name) + ["default"])
    }

    var validation: String? {
        if !ProfileName.isValid(name) { return hqText(ProfileName.hint) + " " + hqText("Use up to 64 characters.") }
        if taken.contains(name) { return hqText(ProfileName.taken) }
        return nil
    }

    /// This stage is local. In particular, following an install link never creates a review or a profile.
    func beginReview(_ id: String) {
        guard current, restriction == nil, !loading, !saving, review == nil,
              let entry = catalog?.entries.first(where: { $0.id == id }), canReview(entry) else { return }
        let used = taken
        let base = ProfileName.isValid(id) ? id : "agent"
        name = base
        var number = 2
        while used.contains(name) {
            let suffix = "-\(number)"
            name = String(base.prefix(ProfileName.maxLength - suffix.count)) + suffix
            number += 1
        }
        failure = nil
        reviewID = UUID()
        review = entry
    }

    func prepareInstructions(download: @Sendable (URL, Int) async throws -> Data = MarketAgentAssets.instructions) async {
        guard instructionsOnly, let entry = review, let releases, instructions == nil,
              canReview(entry), !saving else { return }
        let token = reviewID
        failure = nil
        do {
            let text = try await releases.read(entry, download: download)
            guard token == reviewID, review != nil, current, !Task.isCancelled else { return }
            instructions = text
        } catch {
            guard token == reviewID, review != nil, current, !Task.isCancelled else { return }
            failure = hqText("HQ couldn’t verify these instructions. No Bot was added.")
        }
    }

    func cancelReview() {
        guard !saving else { return }
        review = nil
        instructions = nil
        name = ""
        failure = nil
    }

    func confirm() async {
        guard let entry = review, !saving, !loading, validation == nil else { return }
        if let restriction { failure = restriction; return }
        guard canReview(entry), !instructionsOnly || instructions != nil else { return }
        let requested = name
        saving = true
        defer { saving = false }
        do {
            let copy = MarketAgentCopy(catalogID: entry.id, name: requested, version: entry.version)
            let notes: [String]
            if instructionsOnly {
                guard let instructions else { return }
                let response = try await client.call("profiles.create", [
                    "name": .string(requested), "description": .string(entry.title), "soul": .string(instructions),
                    "no_skills": true, "no_alias": true, "mirror_credentials": false, "share_auth": false
                ], timeout: .seconds(300))
                guard current else { return }
                guard response["ok"]?.bool == true, response["name"]?.string == requested,
                      response["soul_written"]?.bool == true, response["error"] == nil else { throw ProfilesFailure.unreadable }
                // This Bot has no catalog receipt. Keep it out of the Installed filter.
                basicBots.append(copy)
                notes = response["warnings"]?.array?.isEmpty == false
                    ? [hqText("Hermes reported a setup issue. Check this Bot’s settings before chatting.")] : []
            } else {
                notes = try await MarketAgentCatalog.add(entry, name: requested, via: client)
                guard current else { return }
                catalog?.copies.append(copy)
            }
            added = copy
            warnings = notes
            failure = nil
            review = nil
            instructions = nil
            name = ""
            // Refresh the roster without selecting the new Bot or changing any chat.
            app.refreshBots()
        } catch {
            guard current else { return }
            if instructionsOnly {
                if (error as? RPCError)?.code == 4062 {
                    failure = hqText("Hermes couldn’t add this profile. Check the name and requirements.")
                } else {
                    mustRefresh = true
                    failure = hqText("Hermes didn’t confirm the new profile. Check Bots before trying again.")
                    app.refreshBots()
                }
                return
            }
            switch PagesREST.status(error) {
            case 400, 422:
                failure = hqText("Hermes couldn’t add this profile. Check the name and requirements.")
            case 401, 403:
                failure = hqText("This account can’t add agents. Check your gateway access.")
            case 404, 405, 409, 410, 412:
                mustRefresh = true
                failure = hqText("The name or release may have changed. Close this review and refresh Agents.")
            default:
                mustRefresh = true
                failure = hqText("Hermes didn’t confirm the new profile. Check Installed before trying again.")
            }
        }
    }

    func open(_ copy: MarketAgentCopy) async {
        guard current, copy.recall == nil else { return }
        if !app.bots.contains(where: { $0.id == copy.name }) { await app.botStore?.refresh() }
        guard current, let tabs = MainTabController.current, tabs.services === app else { return }
        guard app.bots.contains(where: { $0.id == copy.name }) else {
            failure = hqText("This profile isn’t available in Bots yet. Refresh Agents and try again.")
            return
        }
        let go = { [self] in
            guard current, tabs.services === app else { return }
            KeyCommands.openBotChat(copy.name, root: tabs)
        }
        if navigation?.presentingViewController != nil { navigation?.dismiss(animated: true, completion: go) }
        else { go() }
    }
}
