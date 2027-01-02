import UIKit

/// All Tools changes the same visible toolsets as the individual switches.
@MainActor struct ToolsetSwitchReview {
    let profile: String
    let turningOff: [Toolset]
    let stayingOn: [String]
    let serversKnown: Bool

    static func changes(_ rows: [Toolset], to enabled: Bool) -> [Toolset] {
        rows.filter { !Toolset.hidden.contains($0.name) && $0.enabled != enabled }
    }

    init(profile: String, rows: [Toolset], enabledServers: [String]?) {
        self.profile = profile
        turningOff = Self.changes(rows, to: false)
        stayingOn = rows.filter { Toolset.hidden.contains($0.name) && $0.enabled }.map(\.label) + (enabledServers ?? [])
        serversKnown = enabledServers != nil
    }

    func matches(profile: String, rows: [Toolset]) -> Bool {
        self.profile == profile && Set(turningOff) == Set(Self.changes(rows, to: false))
    }

    var message: String {
        var lines = [hqText("Turning off"), turningOff.map(\.label).joined(separator: ", ")]
        if serversKnown || !stayingOn.isEmpty {
            lines += ["", hqText("Staying on"), stayingOn.isEmpty
                ? hqText("No other toolsets or MCP servers are on.") : stayingOn.joined(separator: ", ")]
        }
        if !serversKnown { lines += ["", hqText("MCP servers are unchanged. Their status is unavailable.")] }
        return (lines + ["", hqText("Changes apply to new chats.")]).joined(separator: "\n")
    }

    static func read(_ store: CapabilitiesStore, profile: String) async throws -> Self {
        let rows = try await store.toolsets(profile)
        // Read only. The connector editor's mcpServers method can repair an unfinished write.
        let result = try? await store.client.call("mcp.servers.list", ["profile": .string(profile)], timeout: .seconds(5))
        let list = result?["servers"]?.array
        let servers = list.flatMap { list -> [String]? in
            var enabled = [String]()
            for server in list {
                guard let name = RosterText.trimmed(server["name"]) else { return nil }
                if server["enabled"]?.bool != false { enabled.append(name) }
            }
            return enabled
        }
        return Self(profile: profile, rows: rows, enabledServers: servers)
    }
}

extension CapabilitiesModel {
    func reviewToolsets(_ confirm: @escaping @MainActor () -> Void) {
        guard let store, !readOnly, toolToggling.isEmpty, let toolsets, !toolsets.isEmpty else { return }
        let profile = self.profile
        toolToggling = Set(toolsets.map(\.name))
        startLoadTask { [weak self] in
            defer { self?.toolToggling = [] }
            let result: ToolsetSwitchReview
            do { result = try await ToolsetSwitchReview.read(store, profile: profile) }
            catch {
                guard let self, !Task.isCancelled, self.profile == profile, self.store === store,
                      self.presenter?.viewIfLoaded?.window != nil else { return }
                FailureAlert.present(error, fallbackTitle: hqText("Tools"), from: self.presenter)
                return
            }
            guard let self, !Task.isCancelled, self.profile == profile, self.store === store,
                  self.presenter?.viewIfLoaded?.window != nil else { return }
            guard !result.turningOff.isEmpty, result.matches(profile: profile, rows: self.toolsets ?? []) else {
                FailureAlert.present(title: hqText("Tools"), reason: hqText("These choices changed. Refresh and try again."), from: self.presenter)
                return
            }
            TextPrompt.confirm(title: String(format: hqText("Turn Off Toolsets for %@?"), self.botName),
                               message: result.message, action: hqText("Turn Off"), from: self.presenter) { [weak self] in
                guard let self, self.store === store, !self.readOnly,
                      result.matches(profile: self.profile, rows: self.toolsets ?? []) else { return }
                confirm()
            }
        }
    }
}
