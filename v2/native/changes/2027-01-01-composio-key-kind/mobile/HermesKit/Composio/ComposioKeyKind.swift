import Foundation

nonisolated extension ComposioKeychain {
    static let projectKeyHelp = "This is a different kind of Composio key. HQ needs a project API key, which starts with ak_. In Composio, choose Platform, open your project, then go to Settings › API Keys."

    /// Why HQ can't use this key, or nil. Composio's For You (`ck_`), user (`uak_`) and organization (`oak_`) keys
    /// are refused as a project key. Keys with any other start are left for Composio to judge.
    static func refusal(_ key: String) -> String? {
        if ["ck_", "uak_", "oak_"].contains(where: { key.hasPrefix($0) }) { return projectKeyHelp }
        return plausible(key) ? nil : "That doesn’t look like a Composio key."
    }
}
