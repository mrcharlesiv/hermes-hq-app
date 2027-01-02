import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor
struct UpstreamCompatibility2027Tests {
    @Test func openClawCapabilitiesIncludeApprovalReviewEvidence() {
        #expect(OpenClawFrame.defaultCaps.contains("approval-review-evidence"))
    }

    @Test func openClawApprovalCanDecideFalseDisablesAllChoicesAndUsesDetail() throws {
        let locked: JSONValue = [
            "id": "apr-1",
            "canDecide": false,
            "allowedDecisions": ["allow-once", "allow-always", "deny"],
            "request": [
                "presentation": [
                    "kind": "plugin",
                    "title": "Restricted approval",
                    "detail": "Only the request creator can decide this approval.",
                ],
            ],
        ]
        #expect(OpenClawTranslation.approvalDecisions(locked, kind: "plugin").isEmpty)
        let row = try #require(OpenClawTranslation.pendingApprovalRow(from: locked, defaultKind: "plugin"))
        #expect(row.row["description"]?.string?.contains("Only the request creator can decide this approval.") == true)

        let nestedLocked: JSONValue = [
            "id": "apr-2",
            "allowedDecisions": ["allow-once", "deny"],
            "request": ["canDecide": false],
        ]
        #expect(OpenClawTranslation.approvalDecisions(nestedLocked, kind: "exec").isEmpty)
    }

    @Test func openClawSubagentCompletionNoticeProjectsSafely() {
        let payload: JSONValue = [
            "messages": [
                [
                    "role": "custom",
                    "customType": "subagent-completion-notice",
                    "display": true,
                    "content": "Helper finished indexing 3 files.",
                    "details": ["secretToken": "do-not-render"],
                    "timestamp": 1_760_000_000_000,
                ],
                [
                    "role": "custom",
                    "customType": "subagent-completion-notice",
                    "display": false,
                    "content": "Hidden internal notice",
                ],
                [
                    "role": "custom",
                    "customType": "internal-note",
                    "display": true,
                    "content": "Unrecognized custom entry",
                ],
            ],
        ]
        let page = OpenClawTranslation.historyPage(sessionKey: "agent:main:main", profile: "main",
                                                   payload: payload, requestedLimit: 20, requestedOffset: 0)
        let rows = page["messages"]?.array ?? []
        #expect(rows.count == 1)
        #expect(rows[0]["role"]?.string == "system")
        #expect(rows[0]["content"]?.string == "Helper finished indexing 3 files.")
        #expect(!(rows[0]["content"]?.string?.contains("do-not-render") ?? false))
    }

    @Test func openClawUsageOmitsIncompleteCosts() {
        let partialCost: JSONValue = [
            "cost": ["status": "partial"],
            "totals": ["input": 1200, "output": 400, "totalCost": 0.42],
        ]
        let sessions: JSONValue = [
            "aggregates": [
                "sessionCount": 2,
                "byModel": [["model": "demo-model", "totals": ["input": 1200, "output": 400, "totalCost": 0.42]]],
            ],
        ]
        let partial = OpenClawTranslation.usageAnalyticsPayload(costPayload: partialCost, sessionsUsagePayload: sessions, days: 7)
        #expect(partial["totals"]?["total_estimated_cost"] == nil)
        #expect(partial["totals"]?["cost_status"]?.string == "partial")
        #expect(partial["by_model"]?.array?.first?["estimated_cost"] == nil)

        let completeCost: JSONValue = [
            "totals": ["input": 1200, "output": 400, "totalCost": 0.42],
        ]
        let complete = OpenClawTranslation.usageAnalyticsPayload(costPayload: completeCost, sessionsUsagePayload: sessions, days: 7)
        #expect(complete["totals"]?["total_estimated_cost"]?.double == 0.42)
        #expect(complete["by_model"]?.array?.first?["estimated_cost"]?.double == 0.42)
    }

    @Test func openClawDreamingPortalsAndUpdatesRespect20261227Handshake() async {
        let handshake = OpenClawHandshakeInfo.parse(from: [
            "server": ["version": "2026.12.27"],
            "auth": ["scopes": ["operator.read", "operator.write", "operator.admin"]],
            "features": ["methods": ["agents.list", "doctor.memory.status", "update.status", "system.info", "backup.status"]],
        ])
        let client = FakeOpenClawNativeClient(handshake: handshake)
        client.on("agents.list") { _, _ in ["defaultId": "main", "agents": [["id": "main", "name": "Otto"]]] }
        client.on("doctor.memory.status") { _, _ in ["provider": "memory-core", "files": 4, "chunks": 12] }
        client.on("update.status") { _, _ in
            [
                "effectiveChannel": "stable",
                "schedule": [
                    "install": [
                        "kind": "host",
                        "owner": ["displayName": "Homebrew", "updateHint": "Run brew upgrade openclaw"],
                    ],
                ],
            ]
        }

        let dreaming = OpenClawDreamingModel(client: client, account: client.account, bots: [])
        await dreaming.load()
        #expect(dreaming.dreamingUnavailable)
        #expect(dreaming.diaryError == nil)
        #expect(dreaming.sceneLine(wide: false) == "Dreaming is not available on this OpenClaw version")
        #expect(!client.recordedCalls.contains { $0.method == "doctor.memory.dreamDiary" })

        let systems = OpenClawSystemsWorktreesModel(client: client, account: client.account)
        await systems.loadPortals()
        #expect(systems.portalsUnsupported)
        #expect(!client.recordedCalls.contains { $0.method == "portal.list" })

        let control = OpenClawGatewayControlModel(client: client, account: client.account, initialTab: .updates)
        await control.loadAll()
        #expect(control.installKind == "host")
        #expect(control.installOwnerName == "Homebrew")
        #expect(control.installUpdateHint == "Run brew upgrade openclaw")
        #expect(!client.recordedCalls.contains { $0.method == "node.list" })
    }

    @Test func hermes113SpendFileDiffAndOptionalApprovals() {
        let spendParams: JSONValue = [
            "request_id": "spend-1",
            "kind": "approval",
            "approval_kind": "spend",
            "title": "Approve API spend",
            "description": "This job estimates $1.50 in paid calls.",
            "choices": ["once", "session", "always", "deny"],
        ]
        #expect(ApprovalDetails.kind(of: spendParams) == .spend)
        #expect(ApprovalDetails.kind(of: spendParams).isProse)
        #expect(ApprovalDetails.alertTitle(spendParams) == "Approve API spend")
        #expect(ServerRequestCenter.offeredApprovalChoices(spendParams) == ["once", "deny"])

        let diffParams: JSONValue = [
            "request_id": "diff-1",
            "command": "patch src/app.ts",
            "description": "Update app entrypoint",
            "choices": ["once", "deny"],
            "file_diff": ["path": "src/app.ts", "diff": "@@ -1 +1 @@\n-old\n+new", "partial": true],
            "optional": true,
        ]
        let details = ApprovalDetails(diffParams)
        #expect(details.fileDiff?.path == "src/app.ts")
        #expect(details.fileDiff?.partial == true)
        #expect(details.optional)
        #expect(details.needsReview)
        #expect(SpokenApproval.readInChat(diffParams))
        let texts = details.lines(besides: "Update app entrypoint").map(\.text)
        #expect(texts.contains("File: src/app.ts"))
        #expect(texts.contains("Middle of diff omitted for length."))
        #expect(texts.contains("Optional — send a message to skip."))

        let client = PromptFakeClient()
        client.setReady([:])
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        center.bound(runtime: "rt-1", previous: nil, profile: "otto", profileParam: "otto", storedId: nil)
        center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: "rt-1", seq: nil,
                                    payload: ["id": "srq-opt", "method": "approval", "epoch": 1, "params": diffParams]))
        #expect(center.prompts(for: ["rt-1"]).approvals.count == 1)
        center.receive(GatewayEvent(type: "message.start", sessionId: "rt-1", seq: nil, payload: [:]))
        #expect(center.prompts(for: ["rt-1"]).approvals.isEmpty)
    }

    @Test func hermes113ModelOptionsFallbackAndVoiceDefaults() {
        let options = ModelOptions(json: [
            "model": "gpt-5.4-mini",
            "provider": "openai",
            "serving_fallback": [
                "active": true,
                "provider": "openrouter",
                "model": "claude-sonnet-4",
                "primary_provider": "openai",
                "primary_model": "gpt-5.4-mini",
                "reason": "rate_limit",
                "retry_after_s": 45,
            ],
            "selection_warnings": ["Primary provider is cooling down."],
            "providers": [
                ["slug": "openai", "name": "OpenAI", "models": ["gpt-5.4-mini"], "unreachable": true],
            ],
        ])
        #expect(options.servingFallback?.active == true)
        #expect(options.servingFallback?.primaryModel == "gpt-5.4-mini")
        #expect(options.selectionWarnings == ["Primary provider is cooling down."])
        #expect(options.providers.first?.unreachable == true)

        #expect(VoiceSettingsCatalog.enumOptions["stt.local.model"]?.first == "tinyasr")
        #expect(VoiceSettingsCatalog.optionLabels["stt.local.model"]?["tinyasr"] == "TinyASR")
        #expect(VoiceSettingsCatalog.enumOptions["stt.openai.model"]?.first == "gpt-transcribe")
    }
}
