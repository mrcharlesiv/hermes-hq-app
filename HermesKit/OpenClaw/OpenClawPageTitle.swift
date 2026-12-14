// One visible name per OpenClaw destination across search, More, Settings, pins and navigation bars.
// The route IDs stay independent of the copy. Former names are search terms in SettingsSearch.
nonisolated enum OpenClawPageTitle {
    static var models: String { String(localized: "Models") }
    static var search: String { String(localized: "Web Search") }
    static var config: String { String(localized: "Gateway Config") }
    static var approvals: String { String(localized: "Approvals") }
    static var questions: String { String(localized: "Questions") }
    static var voice: String { String(localized: "Voice & Speech") }
    static var devices: String { String(localized: "Devices & Nodes") }
    static var status: String { String(localized: "Gateway Status") }
    static var labs: String { String(localized: "Labs") }
    static var debug: String { String(localized: "Debug & Logs") }
    static var about: String { String(localized: "About & Updates") }
    static var secrets: String { String(localized: "Secrets & Env") }
    static var profile: String { String(localized: "Profile") }
    static var skills: String { String(localized: "Skills") }
    static var skillWorkshop: String { String(localized: "Skill Workshop") }
    static var plugins: String { String(localized: "Plugins") }
    static var mcp: String { String(localized: "MCP Servers") }
    static var channels: String { String(localized: "Channels") }
    static var dreaming: String { String(localized: "Dreaming") }
    static var memory: String { String(localized: "Memory & Wiki") }
    static var memoryImport: String { String(localized: "Memory Import") }
    static var workboard: String { String(localized: "Workboard") }
    static var dashboards: String { String(localized: "Dashboards") }
    static var activity: String { String(localized: "Activity") }
    static var systems: String { String(localized: "Systems") }
    static var portals: String { String(localized: "Portals") }
    static var live: String { String(localized: "Live Workspace") }
    static var custodian: String { String(localized: "Ask OpenClaw") }
    static var meetings: String { String(localized: "Meetings") }
    static var files: String { String(localized: "Agent Files") }
}
