import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("Authority rewind", .serialized)
struct RewindMutationTests {
    nonisolated static let rows: [JSONValue] = [
        ["row_id": 10, "role": "user", "content": "Earlier ask"],
        ["row_id": 11, "role": "assistant", "content": "Earlier answer"],
        ["row_id": 20, "role": "user", "content": "Latest ask"],
        ["row_id": 21, "role": "assistant", "content": "Latest answer"],
    ]
    func fixture() -> MenusFixtureChat {
        RewindMutation.resetPending()
        let f = MenusFixtureChat()
        f.client.setReady(["session_authority": true])
        f.script.on("session.resume") { _, attempt in
            ["session_id": "owner", "revision": 7, "execution_generation": 3,
             "messages": .array(attempt == 1 ? Self.rows : Array(Self.rows.prefix(2)))]
        }
        f.script.on("session.mutate") { p, _ in
            let row = p["payload"]?["target_message_id"]?.int ?? 20
            return ["operation": "rewind", "session_id": "owner", "revision": 8, "execution_generation": 4,
                    "rewound_count": 2, "target_message": ["id": .number(Double(row)), "content": row == 10 ? "Earlier ask" : "Latest ask"]]
        }
        f.script.on("prompt.submit") { _, _ in ["status": "accepted"] }
        // Loaded phone page intentionally omits the earlier turn.
        f.session.messages = Hydration.fold(Array(Self.rows.suffix(2))).messages
        f.session.rebuildIndex()
        f.session.hasOlder = true
        return f
    }
    func waitForSubmit(_ f: MenusFixtureChat) async {
        for _ in 0..<200 {
            if !f.params("prompt.submit").isEmpty { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func undoUsesFullHistoryFencesAndReceiptPrefill() async throws {
        let f = fixture()
        var prefill = ""
        f.session.slashHooks.prefill = { prefill = $0 }
        await f.session.performSlash("/undo 2", recordInput: true)
        let sent = try #require(f.params("session.mutate").first)
        #expect(Set(sent.keys) == ["session_id", "request_id", "expected_revision", "expected_generation", "operation", "payload", "profile"])
        #expect(sent["session_id"] == "owner")
        #expect(sent["expected_revision"] == 7 && sent["expected_generation"] == 3)
        #expect(sent["payload"] == ["target_message_id": 10])
        #expect(sent["operation"] == "rewind" && sent["profile"] == "default")
        #expect(UUID(uuidString: sent["request_id"]?.string ?? "") != nil)
        #expect(prefill == "Earlier ask")
        #expect(f.params("session.resume").count == 2)
        #expect(f.params("session.resume").allSatisfy { $0["omit_messages"] == nil && $0["limit"] == nil })
        #expect(!f.session.messages.contains { $0.rowId == 20 })
        #expect(!f.session.hasOlder)
        #expect(f.params("prompt.submit").isEmpty && f.params("slash.exec").isEmpty)
    }
    @Test func retrySubmitsReceiptTextNormally() async throws {
        let f = fixture()
        await f.session.performSlash("/retry", recordInput: true)
        await waitForSubmit(f)
        let sent = try #require(f.params("prompt.submit").first)
        #expect(sent["text"] == "Latest ask")
        #expect(!sent.keys.contains { $0.contains("truncate") || $0 == "rebind_survivor_row_ids" })
        #expect(f.params("session.mutate").first?["payload"] == ["target_message_id": 20])
        #expect(f.session.menus.rewinds.isEmpty)
    }
    @Test(arguments: ["edit", "regenerate", "rewind"])
    func messageActionsUseMutationThenPlainSubmit(_ action: String) async throws {
        let f = fixture()
        let id = try #require(f.session.messages.first?.id)
        var failure: String?
        let started: Bool
        switch action {
        case "edit": started = f.session.edit(id, to: "Changed ask") { failure = $0 }
        case "regenerate": started = f.session.regenerate { failure = $0 }
        default: started = f.session.rewind(to: id) { failure = $0 }
        }
        #expect(started)
        await waitForSubmit(f)
        #expect(failure == nil)
        #expect(f.params("session.mutate").count == 1)
        let sent = try #require(f.params("prompt.submit").first)
        #expect(sent["text"] == .string(action == "edit" ? "Changed ask" : "Latest ask"))
        #expect(!sent.keys.contains { $0.contains("truncate") || $0 == "rebind_survivor_row_ids" })
    }
    @Test func lostReplyReplaysBeforeDerivingAnotherTarget() async throws {
        let f = fixture()
        f.script.on("session.mutate") { _, attempt in
            if attempt == 1 { throw RPCError.timedOut("session.mutate", after: .seconds(60)) }
            return ["session_id": "owner", "operation": "rewind", "rewound_count": 2,
                    "target_message": ["id": 20, "content": "Latest ask"]]
        }
        await #expect(throws: RPCError.self) { try await f.session.authorityRewind(.undo(1)) }
        #expect(f.params("session.resume").count == 1)
        try await f.session.authorityRewind(.undo(1))
        let writes = f.params("session.mutate")
        #expect(writes.count == 2 && writes[0] == writes[1])
        #expect(f.params("session.resume").count == 2, "only the post-commit refresh, no new target")
    }
    @Test func refusalDoesNotAutomaticallyRefenceOrSend() async {
        let f = fixture()
        f.script.on("session.mutate") { _, _ in throw RPCError(code: 4001, message: "revision_conflict", data: nil) }
        await f.session.performSlash("/retry", recordInput: true)
        #expect(f.params("session.mutate").count == 1)
        #expect(f.params("prompt.submit").isEmpty)
        #expect(f.session.messages.contains { $0.rowId == 20 })
    }
    @Test func failedRefreshRetriesReceiptNotAnotherCut() async throws {
        let f = fixture()
        f.script.on("session.resume") { _, attempt in
            if attempt == 2 { throw RPCError.timedOut("session.resume", after: .seconds(30)) }
            return ["session_id": "owner", "revision": 7, "execution_generation": 3,
                    "messages": .array(attempt == 1 ? Self.rows : [])]
        }
        await #expect(throws: MenusError.self) { try await f.session.authorityRewind(.undo(1)) }
        try await f.session.authorityRewind(.undo(1))
        #expect(f.params("session.mutate").count == 1)
        #expect(f.session.messages.isEmpty)
    }
    @Test func busyAndInvalidArgumentsDoNotWrite() async {
        let f = fixture()
        for command in ["/undo 0", "/undo -1", "/undo 1.5", "/retry extra", "/undo 999"] {
            await f.session.performSlash(command, recordInput: true)
        }
        f.session.turn.busy = true
        await f.session.performSlash("/undo", recordInput: true)
        #expect(f.params("session.mutate").isEmpty)
        #expect(f.params("prompt.submit").isEmpty && f.params("session.interrupt").isEmpty)
    }
    @Test func selectionExcludesArchivedDisplayOnlyAndCompactionRows() {
        #expect(!RewindMutation.isUserTurn(["row_id": 1, "role": "user", "content": "Ask", "archived": true]))
        #expect(!RewindMutation.isUserTurn(["row_id": 1, "role": "user", "content": "Note", "display_kind": "delivery"]))
        #expect(!RewindMutation.isUserTurn(["row_id": 1, "role": "user", "content": "[CONTEXT SUMMARY]: old"]))
        #expect(RewindMutation.isUserTurn(["row_id": 1, "role": "user", "content": "Ask", "display_kind": "steer"]))
        #expect(RewindMutation.text([["type": "text", "text": "a"], ["type": "input_text", "text": "b"]]) == "ab")
        #expect(RewindMutation.text([["type": "text", "text": "a", "annotations": []]]) == nil)
        #expect(RewindMutation.text([["type": "image", "url": "example.com"]]) == nil)
    }
    @Test func unsupportedMediaRefusedBeforeCut() async {
        let f = fixture()
        f.script.on("session.resume") { _, _ in
            ["session_id": "owner", "revision": 7, "execution_generation": 3,
             "messages": [["role": "user", "row_id": 20, "content": [["type": "image", "url": "example.com"]]]]]
        }
        await f.session.performSlash("/retry", recordInput: true)
        #expect(f.params("session.mutate").isEmpty)
    }
    @Test func rewindRemovesLocallySentDurableTurnBeforeHistoryMerge() async throws {
        let f = fixture()
        let user = ChatMessage(id: "local-user-previous", role: .user, parts: [.text("Latest ask")], timestamp: Date(), rowId: 20)
        let answer = ChatMessage(id: "local-assistant-previous", role: .assistant, parts: [.text("Latest answer")], timestamp: Date(), rowId: nil)
        f.session.messages = Hydration.fold(Array(Self.rows.prefix(2))).messages + [user, answer]
        f.session.rebuildIndex()
        try await f.session.authorityRewind(.retry)
        #expect(!f.session.messages.contains { $0.id == user.id || $0.id == answer.id })
        #expect(f.session.messages.filter { $0.plainText == "Latest ask" }.count == 1)
    }
    @Test func unresolvedCutCannotBeSpentByDifferentIntent() async {
        let f = fixture()
        f.script.on("session.mutate") { _, _ in throw RPCError.timedOut("session.mutate", after: .seconds(60)) }
        await f.session.performSlash("/undo", recordInput: true)
        await f.session.performSlash("/retry", recordInput: true)
        #expect(f.params("session.mutate").count == 1)
        #expect(f.params("prompt.submit").isEmpty)
    }
    @Test func mutationSnapshotSuppliesMissingFences() async throws {
        let f = fixture()
        f.script.on("session.resume") { _, _ in ["session_id": "owner", "messages": .array(Self.rows)] }
        f.client.onRest { path, _ in
            #expect(path.hasSuffix("/mutation-snapshot"))
            return encodeJSON(["session_id": "owner", "exists": true, "runtime_revision": 12, "runtime_generation": 5])
        }
        try await f.session.authorityRewind(.undo(1))
        #expect(f.params("session.mutate").first?["expected_revision"] == 12)
        #expect(f.params("session.mutate").first?["expected_generation"] == 5)
    }
    @Test func malformedReceiptKeepsRequestIdentity() async {
        let f = fixture()
        f.script.on("session.mutate") { _, _ in [:] }
        await f.session.performSlash("/undo", recordInput: true)
        await f.session.performSlash("/undo", recordInput: true)
        let writes = f.params("session.mutate")
        #expect(writes.count == 2 && writes[0] == writes[1])
        #expect(f.params("prompt.submit").isEmpty)
    }
    @Test func busyMessageActionDoesNotInterrupt() throws {
        let f = fixture()
        let id = try #require(f.session.messages.first?.id)
        f.session.turn.busy = true
        let edited = f.session.edit(id, to: "Changed") { _ in }
        #expect(!edited)
        #expect(f.params("session.interrupt").isEmpty)
        #expect(f.params("session.mutate").isEmpty)
    }
    @Test func omittedHistoryIsNotUsedToDeriveTarget() async {
        let f = fixture()
        f.script.on("session.resume") { _, _ in
            ["session_id": "owner", "messages": .array(Self.rows), "messages_omitted": true, "revision": 7, "execution_generation": 3]
        }
        await f.session.performSlash("/undo", recordInput: true)
        #expect(f.params("session.mutate").isEmpty)
    }
    @Test func refusedResubmitDoesNotRestoreRewoundTranscript() async throws {
        let f = fixture()
        f.script.on("prompt.submit") { _, _ in throw RPCError(code: 4001, message: "prompt refused", data: nil) }
        try await f.session.authorityRewind(.retry)
        await waitForSubmit(f)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!f.session.messages.contains { $0.rowId == 20 || $0.rowId == 21 })
        #expect(f.session.menus.rewinds.isEmpty)
    }
    @Test func legacySlashStillUsesExecutor() async {
        let f = fixture()
        f.client.setReady(["session_authority": false])
        f.script.on("slash.exec") { _, _ in ["output": "Legacy undo"] }
        await f.session.performSlash("/undo 2", recordInput: true)
        #expect(f.params("slash.exec").first?["command"] == "undo 2")
        #expect(f.params("session.mutate").isEmpty)
    }
}
