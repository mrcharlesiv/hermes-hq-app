import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor struct ProofHelperReadsTests {
    @Test func helperReadsStayWithTheirBotAcrossQuickNavigation() async throws {
        let gateway = ProofGateway("helper-scope", extraCapabilities: [.pushRelay])
        let shared = BotsTest.session("shared", preview: "Done", lastActive: 1)
        let roster = BotsTest.profilesResult([BotsTest.row("default", canonical: shared), BotsTest.row("ivy", canonical: shared)])
        gateway.on("profiles.list") { _ in roster }
        gateway.on("subagent.list") { _ in ["subagents": []] }
        gateway.on("subagent.roster") { params in
            if params["profile"] == "ivy" { return ["sessions": []] }
            return ["sessions": [["session_id": "shared", "subagents": 1, "background": 0,
                                  "tasks": [["subagent_id": "child", "status": "running", "goal": "Read fixtures"]]]]]
        }
        gateway.onREST { _, path, _, _ in
            if path == "/api/profiles" { return try roster.encoded() }
            if [WorkingLedgerWatch.ledgerPath, WorkingLedgerWatch.servePath].contains(path) { return Data("{}".utf8) }
            throw HTTPError(status: 404, body: nil)
        }
        let app = ProofApp(gateway)
        defer { app.close() }
        let model = app.model
        try #require(await proofWait { model.botStore?.phase == .full && model.bots.count == 2 })
        let activity = try #require(model.activityStore)
        func counts(_ step: String) {
            var reads: [String: Int] = [:]
            for method in ["profiles.list", "subagent.list", "subagent.roster", "delegation.status", "bot_delivery.list"] {
                for profile in ["default", "ivy"] {
                    reads[method + "/" + profile] = gateway.calls(method).filter { ($0["profile"]?.string ?? "default") == profile }.count
                }
            }
            reads["ledger"] = gateway.requests("GET", WorkingLedgerWatch.ledgerPath).count
            reads["serve"] = gateway.requests("GET", WorkingLedgerWatch.servePath).count
            print("HELPER_READS", step, reads.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        }
        try await Task.sleep(for: .milliseconds(300))
        counts("start")
        model.setBotsListShown(true)
        try await Task.sleep(for: .milliseconds(350))
        counts("bots")
        #expect(model.botStore?.bot(named: "default")?.helpersRunning == true)
        #expect(model.botStore?.bot(named: "ivy")?.helpersRunning == false)
        model.setBotsListShown(false)
        activity.bind(runtimeId: "runtime", profile: "ivy", storedId: "shared")
        activity.setVisible(runtimeId: "runtime", openSubagent: nil)
        try await Task.sleep(for: .milliseconds(150))
        activity.handle(GatewayEvent(type: "subagent.complete", sessionId: "runtime", seq: 1,
                                     payload: ["subagent_id": "child", "status": "completed"]))
        try await Task.sleep(for: .milliseconds(300))
        counts("chat")
        activity.setVisible(runtimeId: nil, openSubagent: nil)
        model.setBotsListShown(true)
        try await Task.sleep(for: .milliseconds(350))
        counts("return")
        model.appDidEnterBackground()
        model.appDidBecomeActive()
        try await Task.sleep(for: .milliseconds(400))
        counts("foreground")
        #expect(model.botStore?.bot(named: "default")?.helpersRunning == true)
        #expect(model.botStore?.bot(named: "ivy")?.helpersRunning == false)
        #expect(model.botStore?.bot(named: "default")?.step == "1 helper working")
        #expect(gateway.calls("subagent.roster").count == 2)
        #expect(gateway.requests("GET", WorkingLedgerWatch.ledgerPath).isEmpty)
        #expect(gateway.requests("GET", WorkingLedgerWatch.servePath).isEmpty)
    }
}
