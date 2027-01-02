import Foundation
import Testing
import UIKit
@testable import HermesHQNative

extension ServerQueueTests {
    @Test(arguments: [SendWhileBusy.auto, .steer])
    func followUpCannotOvertakeAnOlderLocalMessage(mode: SendWhileBusy) async throws {
        let (h, s) = try await busy(holdSupport: false)
        s.send("first", mode: .queue)
        s.send("second", mode: mode)
        await s.typedSteerChain?.value
        #expect(s.queuedMessages.map(\.text) == ["first", "second"])
        let second = try #require(s.queuedMessages.last)
        #expect(!s.canSteer(second.id))
        s.sendQueuedNow(second.id)
        #expect(h.client.calls("session.interrupt").isEmpty)
        #expect(!s.memoSteers(typed: "third"))
        #expect(h.client.calls("session.redirect").isEmpty && h.client.calls("session.steer").isEmpty)
    }

    @Test func restoredQueueBlocksCorrectionsButNotAfterTheMessageStarts() async throws {
        let (h, s) = try await busy()
        let row: JSONValue = ["admission_id": "first", "text": "first", "controls": ["steer"]]
        s.applyServerQueue(from: ["pending": [row]])
        #expect(!s.steersTyped("second", display: nil, attachments: []))
        #expect(!s.memoSteers(typed: "second"))
        await h.emit([h.event("message.start", ["admission_id": "first"])])
        s.applyServerQueue(from: ["pending": [["admission_id": "job", "automation": true, "text": "update"]]])
        #expect(s.steersTyped("second", display: nil, attachments: []))
    }

    @Test func rejectedCorrectionsKeepTheirPlaceAheadOfALaterExplicitQueue() async throws {
        let (h, s) = try await busy()
        h.client.onCall { method, p in
            if method == "session.redirect" { return ["status": "rejected", "delivered": false] }
            return ["status": "queued", "admission_id": p["submission_id"] ?? .null]
        }
        s.send("one")
        s.send("two")
        s.send("three", mode: .queue)
        await s.typedSteerChain?.value
        try #require(await waitUntil { s.queuedMessages.isEmpty })
        #expect(h.client.calls("session.redirect").count == 1)
        #expect(h.client.calls("prompt.submit").compactMap { $0.params["text"]?.string } == ["one", "two", "three"])
    }

    @Test func redirectQueuedByGatewayBlocksLaterRedirectsEvenBeforeASnapshot() async throws {
        let (h, s) = try await busy(holdSupport: false)
        h.client.onCall { _, _ in ["status": "queued"] }
        s.send("one")
        s.send("two")
        await s.typedSteerChain?.value
        #expect(h.client.calls("session.redirect").count == 1)
        #expect(s.queuedMessages.map(\.text) == ["two"])
    }

    @Test func resumedIdleGapSubmitsBehindTheExistingAdmission() async throws {
        let (h, s) = try await busy()
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false])])
        try #require(!s.isRunning)
        s.applyServerQueue(from: ["pending": [["admission_id": "first", "text": "Waiting"]]])
        s.send("Second", mode: .auto)
        try #require(await waitUntil { !h.client.calls("prompt.submit").isEmpty })
        #expect(h.client.calls("prompt.submit").first?.params["queued"] == true)
        #expect(h.client.calls("session.redirect").isEmpty)
    }

    @Test(arguments: [true, false])
    func composerSaveKeepsTheRevisionIfTheOriginalStartsOrTheReplyIsLost(started: Bool) async throws {
        let (h, s) = try await busy()
        let chat = ChatViewController(session: s)
        chat.loadViewIfNeeded()
        s.applyServerQueue(from: ["pending": [["admission_id": "one", "text": "Original", "controls": ["replace"]]]])
        chat.composer.text = "Unrelated draft"
        chat.beginQueueEdit("one")
        try #require(chat.composer.editingQueued)
        chat.composer.text = "Edited words"
        h.client.onCall { method, _ in throw RPCError.connectionLost(method) }
        if started { await h.emit([h.event("message.start", ["admission_id": "one"])]) }
        // Both Return and the primary Save button use submit(), not the banner's onSave.
        chat.composer.submit()
        if !started {
            try #require(await waitUntil { !h.client.calls("prompt.replace_queued").isEmpty && !s.isQueuedSending("one") })
        }
        #expect(chat.composer.editingQueued && chat.composer.text == "Edited words")
        chat.endEditStrip(leaving: true)
        #expect(chat.composer.text == "Edited words\nUnrelated draft")
        #expect(h.client.calls("prompt.replace_queued").count == (started ? 0 : 1))
        #expect(h.client.calls("prompt.submit").isEmpty && h.client.calls("prompt.cancel").isEmpty)
    }

    @Test func serverEditProtectsTheSavedDraftAcrossRelaunch() async throws {
        let h = try ChatHarness(stored: UUID().uuidString, ready: ["session_authority": true])
        h.setPage("24", rows: [])
        let s = h.make()
        try #require(await h.open())
        let chat = ChatViewController(session: s)
        chat.loadViewIfNeeded()
        let center = s.attachmentCenter
        let store = DraftStore(accountId: h.client.account.id)
        func restoredText() -> String? {
            center.flush()
            // Background flush is asynchronous. Join its writer before opening the cold store.
            center.store.flush()
            return store.load { _ in true }[s.draftScope]?.text
        }
        defer {
            center.setText("", scope: s.draftScope, profile: s.profile)
            center.flush()
            s.stopObserving()
        }
        s.applyServerQueue(from: ["pending": [["admission_id": "one", "text": "Original", "controls": ["replace"]]]])
        chat.composer.text = "Unrelated draft"
        try #require(restoredText() == "Unrelated draft")
        chat.beginQueueEdit("one")
        try #require(chat.composer.editingQueued)
        #expect(restoredText() == "Unrelated draft")
        chat.composer.text = ""
        center.returnToDraft(s.draftScope, profile: s.profile, text: nil, attachments: [], setTextIfEmpty: false)
        #expect(chat.composer.text.isEmpty && restoredText() == "Unrelated draft")
        chat.composer.text = "Edited words"
        h.client.onCall { method, _ in throw RPCError.connectionLost(method) }
        (chat.composer.editBanner as? ComposerEditBanner)?.onSave?()
        try #require(await waitUntil { !h.client.calls("prompt.replace_queued").isEmpty && !s.isQueuedSending("one") })
        #expect(restoredText() == "Edited words\nUnrelated draft")
        chat.cancelQueueEdit()
        #expect(restoredText() == "Unrelated draft")
        chat.composer.text = "Next draft"
        #expect(restoredText() == "Next draft")
        #expect(h.client.calls("prompt.submit").isEmpty)
    }

    @Test func serverEditReplacesOnlyTheSelectedAdmission() async throws {
        let (h, s) = try await busy()
        let chat = ChatViewController(session: s)
        chat.loadViewIfNeeded()
        let card = try #require(chat.view.subviews.compactMap { $0 as? ChatQueueCard }.first)
        await h.emit([h.event("session.info", ["running": true, "pending": [
            ["admission_id": "one", "text": "Original", "controls": ["replace"]],
            ["admission_id": "two", "text": "Original"]
        ]])])
        try #require(await waitUntil { card.items.count == 2 })
        #expect(card.rowMenu(card.items[0], sending: false).children.map(\.title).contains("Edit"))
        #expect(!card.rowMenu(card.items[1], sending: false).children.map(\.title).contains("Edit"))
        h.client.onCall { _, p in
            ["admission_id": "replacement", "status": "queued", "ref": ["session_id": p["session_id"] ?? .null]]
        }
        chat.composer.text = "Draft"
        chat.beginQueueEdit("one")
        try #require(chat.composer.text == "Original")
        chat.composer.text = "Revision"
        let banner = try #require(chat.composer.editBanner as? ComposerEditBanner)
        banner.onSave?()
        banner.onSave?()
        // The atomic gateway operation admits the edited prompt at the back, not in place.
        try #require(await waitUntil { s.serverQueuedMessages.map(\.text) == ["Original", "Revision"] })
        #expect(chat.composer.text == "Draft")
        #expect(s.serverQueuedMessages.map(\.id) == ["two", "replacement"])
        let calls = h.client.calls("prompt.replace_queued")
        #expect(calls.count == 1)
        #expect(calls.first?.params["admission_id"] == "one" && calls.first?.params["text"] == "Revision")
        #expect(calls.first?.params["submission_id"]?.nonEmptyString != nil)
        #expect(h.client.calls("prompt.cancel").isEmpty && h.client.calls("prompt.submit").isEmpty)
    }

    @Test(arguments: [true, false]) func unconfirmedServerEditKeepsBothDraftAndRevisionAndNeverResubmits(leaving: Bool) async throws {
        let (h, s) = try await busy()
        let chat = ChatViewController(session: s)
        chat.loadViewIfNeeded()
        s.applyServerQueue(from: ["pending": [["admission_id": "one", "text": "Original", "controls": ["replace"]]]])
        chat.composer.text = "Draft"
        chat.beginQueueEdit("one")
        let banner = try #require(chat.composer.editBanner as? ComposerEditBanner)
        chat.composer.text = "Revision"
        h.client.onCall { method, _ in throw RPCError.connectionLost(method) }
        banner.onSave?()
        try #require(await waitUntil { !h.client.calls("prompt.replace_queued").isEmpty && !s.isQueuedSending("one") })
        #expect(chat.composer.text == "Revision" && chat.composer.editingQueued)
        #expect(s.serverQueuedMessages.map(\.text) == ["Original"])
        s.applyServerQueue(from: ["pending": []])
        banner.onSave?()
        await Task.yield()
        if leaving { chat.endEditStrip(leaving: true) } else { banner.onCancel?() }
        #expect(chat.composer.text == (leaving ? "Revision\nDraft" : "Draft"))
        #expect(h.client.calls("prompt.replace_queued").count == 1)
        #expect(h.client.calls("prompt.cancel").isEmpty && h.client.calls("prompt.submit").isEmpty)
    }

    @Test(arguments: [true, false]) func lostEditReplyRequiresTheExactReplacementIdentity(snapshotFirst: Bool) async throws {
        let (h, s) = try await busy()
        let chat = ChatViewController(session: s)
        chat.loadViewIfNeeded()
        s.applyServerQueue(from: ["pending": [["admission_id": "old", "text": "Cloud", "controls": ["replace"]]]])
        chat.composer.text = "Unrelated draft"
        chat.beginQueueEdit("old")
        let banner = try #require(chat.composer.editBanner as? ComposerEditBanner)
        chat.composer.text = "Oak"
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        h.client.onCall { method, _ in
            guard method == "prompt.replace_queued" else { return [:] }
            for await _ in gate.stream { break }
            throw RPCError.connectionLost(method)
        }
        banner.onSave?()
        try #require(await waitUntil { !h.client.calls("prompt.replace_queued").isEmpty })
        let input = try #require(h.client.calls("prompt.replace_queued").first?.params["submission_id"]?.string)
        let exact: JSONValue = ["pending": [["admission_id": "new", "input_id": .string(input), "text": "Oak"]]]
        if snapshotFirst { s.applyServerQueue(from: exact) }
        else { s.applyServerQueue(from: ["pending": [["admission_id": "other", "input_id": "different", "text": "Oak"]]]) }
        gate.continuation.finish()
        try #require(await waitUntil { !s.isQueuedSending("old") })
        if !snapshotFirst {
            #expect(chat.composer.editingQueued && chat.composer.text == "Oak")
            s.applyServerQueue(from: exact)
            banner.onSave?()
        }
        try #require(await waitUntil { !chat.composer.editingQueued })
        #expect(chat.composer.text == "Unrelated draft")
        #expect(s.serverQueuedMessages.map(\.id) == ["new"])
        #expect(h.client.calls("prompt.replace_queued").count == 1)
        #expect(h.client.calls("prompt.cancel").isEmpty && h.client.calls("prompt.submit").isEmpty)
    }

    @Test func lateEditReceiptCannotResurrectAFinishedReplacement() async throws {
        let (h, s) = try await busy()
        let rid = try #require(s.runtimeSessionId)
        s.applyServerQueue(from: ["pending": [["admission_id": "one", "text": "Original", "controls": ["replace"]]]])
        try #require(s.beginQueuedEdit("one") == "Original")
        let gate = AsyncStream<Void>.makeStream()
        h.client.onCall { method, _ in
            guard method == "prompt.replace_queued" else { return [:] }
            for await _ in gate.stream { break }
            return ["status": "queued", "admission_id": "new", "ref": ["session_id": .string(rid)]]
        }
        let saving = Task { await s.replaceServerQueued("one", runtime: rid, text: "Revision", submission: "new-request") }
        try #require(await waitUntil { !h.client.calls("prompt.replace_queued").isEmpty })
        await h.emit([h.event("message.start", ["admission_id": "new"]),
                      h.event("message.complete", ["admission_id": "new", "text": "Done"])])
        gate.continuation.finish()
        #expect(await saving.value)
        #expect(s.serverQueuedMessages.isEmpty)
        #expect(h.client.calls("prompt.submit").isEmpty && h.client.calls("prompt.cancel").isEmpty)
    }

    @Test func staleServerStopCannotInterruptTheNextTurn() async throws {
        let (h, s) = try await busy()
        let rows: JSONValue = [["admission_id": "one", "text": "First"]]
        s.applyServerQueue(from: ["running": true, "pending": rows])
        s.sendQueuedNow("one") // no known generation
        s.applyServerQueue(from: ["running": true, "execution_generation": 7, "pending": rows])
        s.sendQueuedNow("one")
        s.applyServerQueue(from: ["running": true, "execution_generation": 8, "pending": rows])
        try #require(await waitUntil { !s.isQueuedSending("one") })
        #expect(h.client.calls("session.interrupt").isEmpty)
        #expect(h.client.calls("prompt.cancel").isEmpty && h.client.calls("prompt.submit").isEmpty)
    }

    @Test func stopDoesNotFollowARebindOrAnExpiredHead() async throws {
        let (h, s) = try await busy()
        let row: JSONValue = ["admission_id": "one", "text": "Cloud"]
        s.applyServerQueue(from: ["running": true, "execution_generation": 7, "pending": [row]])
        s.sendQueuedNow("one")
        s.applyServerQueue(from: ["pending": []])
        try #require(await waitUntil { !s.isQueuedSending("one") })
        s.queuedMessages = [QueuedMessage(id: "local", text: "Oak")]
        s.sendQueuedNow("local")
        s.bindRuntime(["session_id": "different-runtime", "running": true, "execution_generation": 7, "pending": []])
        try #require(await waitUntil { !s.isQueuedSending("local") })
        #expect(h.client.calls("session.interrupt").isEmpty)
        #expect(s.queuedMessages.map(\.id) == ["local"])
    }

    @Test func expiredAdmissionsAndQueuedRedirectsDoNotSurviveTheTurn() async throws {
        let (h, s) = try await busy()
        s.applyServerQueue(from: ["running": true, "execution_generation": 6, "pending": []])
        h.client.onCall { _, _ in ["status": "queued"] }
        s.send("Trail")
        await s.typedSteerChain?.value
        try #require(s.hasWaitingServerMessage && s.turn.redirectQueued)
        s.applyServerQueue(from: ["model": "demo"])
        #expect(s.hasWaitingServerMessage)
        s.applyServerQueue(from: ["running": true, "execution_generation": 7,
                                  "pending": [["admission_id": "old", "text": "Trail"]]])
        #expect(!s.turn.redirectQueued && s.hasWaitingServerMessage)
        s.applyServerQueue(from: ["pending": [["admission_id": "old", "status": "terminal", "outcome": "expired", "text": "Trail"]]])
        #expect(!s.hasWaitingServerMessage && s.memoSteers(typed: "Hill"))
        s.send("Hill")
        await s.typedSteerChain?.value
        #expect(h.client.calls("session.redirect").count == 2)
        s.bindRuntime(["session_id": "new-runtime", "running": true, "execution_generation": 1, "pending": []])
        #expect(!s.hasWaitingServerMessage && s.steersTyped("Again", display: nil, attachments: []))
    }

    @Test func reopenRestoresLocalWorkButNotAnExpiredServerFence() async throws {
        let h = try ChatHarness(stored: UUID().uuidString, ready: ["session_authority": true])
        defer { QueueStash.shared.purge(accountId: h.client.account.id) }
        let earlier = h.make()
        earlier.keepQueue()
        earlier.turn.busy = true
        earlier.turn.redirectQueued = true
        earlier.applyServerQueue(from: ["pending": [["admission_id": "old", "text": "Sun"]]])
        earlier.adoptStashedQueue([QueuedMessage(id: "queued-cloud", text: "Cloud")], parked: true)
        earlier.releaseStashedQueue()
        let reopened = h.make()
        reopened.keepQueue()
        reopened.bindRuntime(["session_id": "reopened", "running": false, "pending": []])
        #expect(!reopened.hasWaitingServerMessage && !reopened.turn.redirectQueued)
        #expect(reopened.queuedMessages.map(\.text) == ["Cloud"])
        #expect(reopened.canPromoteLocalMessage("queued-cloud"))
        reopened.releaseStashedQueue()
    }

    @Test func serverStopAndSendOnlyInterruptsTheCurrentGenerationForTheHead() async throws {
        let (h, s) = try await busy()
        let chat = ChatViewController(session: s)
        chat.loadViewIfNeeded()
        let card = try #require(chat.view.subviews.compactMap { $0 as? ChatQueueCard }.first)
        await h.emit([h.event("session.info", ["running": true, "execution_generation": 7, "pending": [
            ["admission_id": "one", "text": "First"], ["admission_id": "two", "text": "Second"]
        ]])])
        try #require(await waitUntil { card.items.count == 2 })
        #expect(card.rowMenu(card.items[0], sending: false).children.map(\.title).contains("Stop and Send"))
        #expect(!card.rowMenu(card.items[1], sending: false).children.map(\.title).contains("Stop and Send"))
        card.onStopAndSend?("two")
        card.onStopAndSend?("one")
        card.onStopAndSend?("one")
        try #require(await waitUntil { !h.client.calls("session.interrupt").isEmpty })
        let calls = h.client.calls("session.interrupt")
        #expect(calls.count == 1 && calls.first?.params["execution_generation"]?.int == 7)
        #expect(calls.first?.params["hold_queue"]?.bool != true)
        #expect(s.serverQueuedMessages.map(\.id) == ["one", "two"])
        #expect(h.client.calls("prompt.cancel").isEmpty && h.client.calls("prompt.submit").isEmpty)
    }

    @Test func explicitQueueGoesToHermesInTypingOrderAndKeepsLaterSendsBehindIt() async throws {
        let (h, s) = try await busy()
        for text in ["one", "one", "two"] {
            s.queuesNextSend = true
            s.send(text)
        }
        #expect(await waitUntil { s.queuedMessages.isEmpty })
        let calls = h.client.calls("prompt.submit")
        #expect(calls.compactMap { $0.params["text"]?.string } == ["one", "one", "two"])
        #expect(calls.allSatisfy { $0.params["queued"]?.bool == true && $0.params["profile"]?.string == "default" })
        #expect(Set(calls.compactMap { $0.params["submission_id"]?.string }).count == 3)
        #expect(s.serverQueuedMessages.map(\.text) == ["one", "one", "two"])
        #expect(h.client.calls("session.redirect").isEmpty)
        s.send("switch to Friday")
        await s.typedSteerChain?.value
        try #require(await waitUntil { s.queuedMessages.isEmpty })
        #expect(h.client.calls("session.redirect").isEmpty && h.client.calls("session.steer").isEmpty)
        #expect(h.client.calls("prompt.submit").compactMap { $0.params["text"]?.string } == ["one", "one", "two", "switch to Friday"])
        #expect(s.isRunning)
        #expect(h.client.calls("session.interrupt").isEmpty)
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false])])
        #expect(h.client.calls("prompt.submit").count == 4)
    }
}
