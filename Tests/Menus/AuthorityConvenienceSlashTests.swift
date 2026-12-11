import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("Menus · authority queue, navigation and reads", .serialized)
struct AuthorityConvenienceSlashTests {
    func fixture() -> MenusFixtureChat {
        let f = MenusFixtureChat()
        f.client.setReady(BranchMutationTests.authorityReady)
        f.script.on("commands.catalog") { _, _ in
            ["commands": ["/fast": ["slash_exec": true, "desktop": "advanced"],
                           "/insights": ["slash_exec": true, "desktop": "advanced"],
                           "/toolsets": ["slash_exec": true, "desktop": "terminal"],
                           "/cron": ["slash_exec": true, "desktop": "terminal"],
                           "/kanban": ["slash_exec": true, "desktop": "advanced"],
                           "/curator": ["slash_exec": true, "desktop": "advanced"]]]
        }
        return f
    }

    @Test(arguments: ["/queue Keep the kite blue", "/q Keep the kite blue"])
    func queueUsesExistingFIFO(_ command: String) async {
        let f = fixture()
        f.session.turn.busy = true
        await f.session.performSlash(command, recordInput: true)
        #expect(f.session.queuedMessages.map(\.text) == ["Keep the kite blue"])
        #expect(f.params("slash.exec").isEmpty && f.params("command.dispatch").isEmpty)
        #expect(f.params("prompt.submit").isEmpty && f.params("session.steer").isEmpty)
        #expect(!f.session.queuesNextSend)
        f.script.on("prompt.submit") { _, _ in ["status": "streaming"] }
        f.session.turn.busy = false
        f.session.observing = true
        f.session.drainQueueHead()
        #expect(await waitUntil { !f.params("prompt.submit").isEmpty })
        #expect(f.params("prompt.submit").first?["text"] == "Keep the kite blue")
        #expect(f.params("prompt.submit").first?["queued"] == true)
    }

    @Test func idleQueueSendsImmediatelyAndPreservesSlashText() async {
        let f = fixture()
        f.script.on("prompt.submit") { _, _ in ["status": "streaming"] }
        await f.session.performSlash("/queue /tools list", recordInput: true)
        #expect(await waitUntil { !f.params("prompt.submit").isEmpty })
        #expect(f.params("prompt.submit").first?["text"] == "/tools list")
        #expect(f.params("tools.show").isEmpty && f.params("slash.exec").isEmpty)
    }

    @Test(arguments: ["/branch", "/fork", "/branch Kite plan"])
    func branchUsesExistingAction(_ command: String) async {
        let f = fixture()
        var titles: [String?] = []
        f.session.slashHooks.branch = { titles.append($0) }
        await f.session.performSlash(command, recordInput: true)
        #expect(titles.count == 1)
        #expect(titles.first! == (command == "/branch Kite plan" ? "Kite plan" : nil))
        #expect(f.params("slash.exec").isEmpty)
    }

    @Test func branchWaitsWhileRunningAndResumeOpensPicker() async {
        let f = fixture()
        var branches = 0
        var pickers = 0
        f.session.slashHooks.branch = { _ in branches += 1 }
        f.session.slashHooks.openSessions = { pickers += 1; return true }
        f.session.turn.busy = true
        await f.session.performSlash("/branch", recordInput: true)
        await f.session.performSlash("/resume", recordInput: true)
        #expect(branches == 0 && pickers == 1)
        #expect(f.params("slash.exec").isEmpty)
    }

    @Test(arguments: ["/fast status", "/insights 7", "/toolsets", "/cron list", "/kanban", "/kanban show demo", "/curator status"])
    func reviewedReadsUseExecutor(_ command: String) async throws {
        let f = fixture()
        f.script.on("slash.exec") { _, _ in ["output": "Demo read result"] }
        await f.session.performSlash(command, recordInput: true)
        let sent = try #require(f.params("slash.exec").first)
        #expect(sent["command"]?.string == String(command.dropFirst()))
        #expect(sent["session_id"] == .string(f.rid1) && sent["profile"] == "default")
        #expect(f.params("command.dispatch").isEmpty)
        #expect(f.session.messages.contains { $0.plainText.contains("Demo read result") })
    }

    @Test(arguments: ["/tools list", "/reload skills", "/reload mcp"])
    func dedicatedRPCs(_ command: String) async throws {
        let f = fixture()
        let method = command == "/tools list" ? "tools.show" : command == "/reload skills" ? "skills.reload" : "reload.mcp"
        f.script.on(method) { _, _ in ["output": "Demo RPC result"] }
        await f.session.performSlash(command, recordInput: true)
        let sent = try #require(f.params(method).first)
        #expect(sent["session_id"] == .string(f.rid1) && sent["profile"] == "default")
        #expect(sent["confirm"] == (method == "reload.mcp" ? true : nil))
        #expect(f.params("slash.exec").isEmpty && f.params("command.dispatch").isEmpty)
        #expect(f.session.messages.contains { $0.plainText.contains("Demo RPC result") })
        if command.hasPrefix("/reload") { #expect(f.params("commands.catalog").count == 1) }
    }

    @Test(arguments: ["/cron remove demo", "/kanban create demo", "/kanban --board demo create x", "/curator run", "/tools disable demo", "/tools list extra", "/reload env", "/reload mcp extra"])
    func writeFormsNeverReachWire(_ command: String) async {
        let f = fixture()
        await f.session.performSlash(command, recordInput: true)
        #expect(f.client.calls.isEmpty)
    }

    @Test func deniedCatalogAndMissingRPCDoNotFallBack() async {
        let f = fixture()
        f.script.on("commands.catalog") { _, _ in ["commands": ["/fast": ["slash_exec": false]]] }
        await f.session.performSlash("/fast", recordInput: true)
        f.script.on("tools.show") { _, _ in throw RPCError(code: -32601, message: "unknown_method") }
        await f.session.performSlash("/tools list", recordInput: true)
        #expect(f.params("slash.exec").isEmpty && f.params("command.dispatch").isEmpty)
    }

    @Test func discoveryIsAuthorityOnly() async throws {
        let f = fixture()
        let catalog = try await f.session.loadCommandsCatalog()
        for name in ["/queue", "/branch", "/resume", "/tools", "/reload", "/fast", "/insights", "/toolsets", "/cron", "/kanban", "/curator"] {
            #expect(SlashCatalog.isListed(name, catalog: catalog))
        }
        var legacy = catalog
        legacy.sessionAuthority = false
        #expect(!SlashCatalog.isListed("/branch", catalog: legacy))
        #expect(!SlashCatalog.isListed("/fast", catalog: legacy))
    }

    @Test func legacyRoutesAreUnchanged() async {
        let f = MenusFixtureChat()
        f.script.on("slash.exec") { _, _ in ["output": "Legacy queue"] }
        await f.session.performSlash("/queue demo", recordInput: true)
        await f.session.performSlash("/branch", recordInput: true)
        await f.session.performSlash("/resume", recordInput: true)
        #expect(f.params("slash.exec").count == 1)
        #expect(f.params("slash.exec").first?["command"] == "queue demo")
        #expect(f.session.queuedMessages.isEmpty)
    }

    @Test func toolsAndReloadResultsAreNotUsageOrSteer() {
        let tools: JSONValue = ["total": 1, "sections": [["name": "demo", "tools": [["name": "demo_read", "description": "Read demo data"]]]]]
        #expect(AuthorityConvenienceSlash.render(tools, method: "tools.show").contains("demo_read"))
        #expect(!AuthorityConvenienceSlash.render(tools, method: "tools.show").contains("Usage:"))
        #expect(AuthorityConvenienceSlash.render(["status": "pending"], method: "reload.mcp") == "MCP reload: pending.")
    }
}
