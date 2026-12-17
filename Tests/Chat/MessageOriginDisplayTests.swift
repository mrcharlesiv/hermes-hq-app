// The stored user row carries the device attribution line (MessageOrigin.apiText). It must never show, and must not
// stop the sent bubble and its stored row from being one message.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Origin suffix display", .serialized)
@MainActor
struct MessageOriginDisplayTests {
    private let png = "data:image/png;base64," + String(repeating: "A", count: 200)

    @Test(arguments: [
        "Demo\n\n[Sent from HQ on iPhone]", "Demo\n\n[Sent from HQ on iPad]", "Demo\n\n[Sent from HQ on Apple Watch]",
        "Demo\n\n[Sent from HQ on Mac “My Mac”]", "Demo\n\n[Sent from HQ on iPhone “Demo phone”]\n", "Demo\r\n\r\n[Sent from HQ on Mac]  \n\n",
    ]) func suffixIsStripped(_ stored: String) {
        #expect(MessageOrigin.strippingSuffix(stored) == "Demo")
        #expect(Hydration.strippingTurnContext(stored) == "Demo")
        #expect(Hydration.displayContent(role: "user", content: .string(stored)) == "Demo")
    }

    @Test func everyApiTextVariantRoundTrips() {
        for origin in [MessageOrigin(kind: .iPhone), MessageOrigin(kind: .mac, name: "My Mac"), MessageOrigin(kind: .watch)] {
            let sent = MessageOrigin.apiText("@file:/demo/a.txt\n\nLook", origin: origin, authority: true) ?? ""
            #expect(MessageOrigin.strippingSuffix(sent) == "@file:/demo/a.txt\n\nLook")
        }
    }

    @Test func legitimatePhraseIsUntouched() {
        for text in ["I wrote [Sent from HQ on iPhone] in the middle\nand more",
                     "[Sent from HQ on iPhone] first\n\nthen text",
                     "ends inline [Sent from HQ on iPhone]",
                     "Demo\n\n[Sent from HQ on Android]",
                     "Demo\n\n[Sent from HQ on iPhone] trailing words"] {
            #expect(MessageOrigin.strippingSuffix(text) == text)
            #expect(Hydration.displayContent(role: "user", content: .string(text)) == text)
            #expect(Hydration.strippingTurnContext(text) == text)
        }
        // Assistant rows are never touched.
        let reply = "Quote:\n\n[Sent from HQ on iPhone]"
        #expect(Hydration.displayContent(role: "assistant", content: .string(reply)) == reply)
    }

    @Test func storedPhotoRowShowsCleanText() {
        let rows: [JSONValue] = [
            ["role": "user", "content": [["type": "text", "text": "what is this?\n\n[Sent from HQ on iPhone]"],
                                         ["type": "image_url", "image_url": ["url": .string(png)]]], "id": 1, "timestamp": 1],
            ["role": "user", "content": [["type": "text", "text": "[Sent from HQ on iPhone]"],
                                         ["type": "image_url", "image_url": ["url": .string(png)]]], "id": 2, "timestamp": 2],
            ["role": "user", "content": "plain\n\n[Sent from HQ on Mac “My Mac”]", "id": 3, "timestamp": 3],
        ]
        let folded = Hydration.fold(rows, pageSeq: 1)
        let users = folded.messages.filter { $0.role == .user }
        #expect(users.count == 3)
        #expect(users.allSatisfy { !$0.plainText.contains("Sent from HQ") })
        #expect(users.first?.plainText == "what is this?")
        #expect(users.last?.plainText == "plain")
    }

    @Test func displayKeyMatchesWithAndWithoutSuffix() {
        let sent = "what is this?"
        let stored = "what is this?\n\n[Sent from HQ on iPhone]"
        #expect(Hydration.userDisplayKey(stored) == Hydration.userDisplayKey(sent))
        let withImage = "[image]\nwhat is this?\n\n[Sent from HQ on Mac “My Mac”]"
        #expect(Hydration.userDisplayKey(withImage) == Hydration.userDisplayKey("[image]\nwhat is this?"))
        // Context Hermes appends after the attribution line goes too.
        #expect(Hydration.strippingTurnContext("Hi\n\n[Sent from HQ on iPhone]\n(Hermes HQ: steer)") == "Hi")
    }

    @Test func sessionListSnippetIsClean() {
        let snippet = Hydration.strippingTurnContext("Plan the trip\n\n[Sent from HQ on iPad]")
        #expect(snippet == "Plan the trip")
    }

    @Test func sentBubbleAndGatewayPromptWithSuffixAreOneBubble() async throws {
        let h = try ChatHarness()
        try h.setPage("24", "perf-page-latest-24.json")
        let s = h.make()
        #expect(await h.open())
        _ = await waitUntil { s.olderTask == nil }
        let baseRows = try ChatFixtures.json("perf-page-latest-24.json")["messages"]?.array ?? []
        let suffixed = "go\n\n[Sent from HQ on iPhone]"   // what the gateway stores and reports as the turn's prompt
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit": return ["status": "streaming", "user_row_id": 5000]
            case "session.activate":
                return ["session_id": "5cc537d1", "running": true, "inflight": ["user": .string(suffixed), "assistant": "Checking. ", "streaming": true]]
            case "session.events.since":
                return ["events": [], "latest_seq": 99, "truncated": true, "count": 0, "epoch": "fixture-epoch", "open_requests": []]
            default: return [:]
            }
        }
        s.send("go", display: nil, origin: MessageOrigin(kind: .iPhone))
        await h.emit([h.event("message.start", seq: 1), h.event("message.delta", ["text": "Checking. "], seq: 2)])
        h.setPage("24", rows: Array(baseRows.suffix(23)) + [
            ["role": "user", "content": .string(suffixed), "row_id": 5000, "timestamp": 1791590000],
            ["role": "assistant", "content": "Checking. ", "row_id": 5001, "timestamp": 1791590001]], hasMore: true)
        h.client.setReady(["heartbeat": true, "change_events": true, "replay_epoch": "fixture-epoch"])
        #expect(await waitUntil { !h.client.calls("session.events.since").isEmpty })
        try? await Task.sleep(for: .milliseconds(150))
        s.flushChanges()
        #expect(s.messages.filter { $0.role == .user && $0.plainText.hasPrefix("go") }.map(\.plainText) == ["go"])
        #expect(s.messages.allSatisfy { !$0.plainText.contains("[Sent from HQ on") })
    }

    @Test func lostSendMatchesStoredRowWithSuffix() {
        #expect(Hydration.userDisplayKey("Demo request\n\n[Sent from HQ on iPhone]") == Hydration.userDisplayKey("Demo request"))
    }

    // MARK: Attachments: Hermes appends its photo hints and attached context after the attribution line

    private let photo = "/Users/me/.hermes/image_cache/upload_demo.jpg"
    private let otherPhoto = "/Users/me/.hermes/image_cache/upload_demo2.png"
    private let hint = "(Hermes HQ: the person is replying from the app.)"

    /// The shapes Hermes stores (or its history reports) for a photo sent with `api_text`, and the words the bubble shows.
    private var photoRows: [(stored: String, shown: String, photos: Int)] {
        let q = AttachmentSender.defaultQuestion
        return [
            ("what is this?\n\n[Sent from HQ on iPhone]\n\n[Image attached at: \(photo)]", "what is this?", 1),
            ("what is this?\n\n[Sent from HQ on iPhone]\n\n@image:\(photo)", "what is this?", 1),
            ("what is this?\n\n[Sent from HQ on iPhone “Demo phone”]\n\n[Image attached at: \(photo)]\n[Image attached at: \(otherPhoto)]", "what is this?", 2),
            ("what is this?\n\n[Sent from HQ on iPad]\n\n[Image attached at: \(photo)]\n\n\(hint)", "what is this?", 1),
            ("\(q)\n\n[Sent from HQ on iPhone]\n\n[Image attached at: \(photo)]", q, 1),
            ("\(q)\n\n[Sent from HQ on iPhone]\n\n@image:\(photo)\n\(hint)", q, 1),
        ]
    }

    @Test func photoRowsHideTheAttributionAndKeepTheirPhotos() {
        for row in photoRows {
            let clean = Hydration.strippingTurnContext(row.stored)
            #expect(!clean.contains("Sent from HQ"), "\(row.stored)")
            let lifted = AttachmentHydration.liftText(clean)
            #expect(lifted.text == row.shown, "\(row.stored)")
            #expect(lifted.attachments.filter { $0.kind == .image }.count == row.photos, "\(row.stored)")
            #expect(Hydration.userDisplayKey(row.stored) == Hydration.userDisplayKey(row.shown), "\(row.stored)")
        }
    }

    @Test func storedNativePhotoTurnFoldsToTheSentBubble() {
        let rows: [JSONValue] = photoRows.enumerated().map { index, row in
            ["role": "user", "id": .number(Double(index + 1)), "timestamp": .number(Double(index + 1)),
             "content": [["type": "text", "text": .string(row.stored)], ["type": "image_url", "image_url": ["url": .string(png)]]]]
        }
        let folded = Hydration.fold(rows, pageSeq: 1)
        let users = folded.messages.filter { $0.role == .user }
        #expect(users.count == photoRows.count)
        for (message, row) in zip(users, photoRows) {
            #expect(!message.plainText.contains("Sent from HQ"), "\(row.stored)")
            #expect(message.plainText == row.shown, "\(row.stored)")
            #expect(folded.meta[message.id]?.attachments.isEmpty == false, "\(row.stored)")
        }
        // The plain string form (a history page without content parts) reads the same.
        let flat = Hydration.fold(photoRows.enumerated().map { index, row in
            ["role": "user", "id": .number(Double(index + 1)), "timestamp": .number(Double(index + 1)), "content": .string(row.stored)]
        }, pageSeq: 1).messages.filter { $0.role == .user }
        #expect(flat.map(\.plainText) == photoRows.map(\.shown))
    }

    @Test func fileTurnHidesTheAttributionBeforeItsAttachedContext() {
        let file = "/Users/me/demo/notes.txt"
        let stored = "@file:\(file)\n\nSummarize this\n\n[Sent from HQ on iPhone]\n\n--- Attached Context ---\n\n"
            + "📄 @file:\(file) (3 tokens)\n```\nhello there\n```"
        let shown = Hydration.displayContent(role: "user", content: .string(stored))
        #expect(!shown.contains("Sent from HQ"))
        #expect(!shown.contains("hello there"))
        let folded = Hydration.fold([["role": "user", "id": 1, "timestamp": 1, "content": .string(stored)]], pageSeq: 1)
        let users = folded.messages.filter { $0.role == .user }
        #expect(users.first?.plainText == "Summarize this")
        #expect(users.first.flatMap { folded.meta[$0.id]?.attachments.map(\.kind) } == [.file])
        #expect(Hydration.userDisplayKey(shown) == Hydration.userDisplayKey("@file:\(file)\n\nSummarize this"))
        #expect(MessageOrigin.strippingSuffix("Summarize this\n\n[Sent from HQ on iPhone]\n\n[Image attached: https://example.com/demo.png]")
                == "Summarize this\n\n[Image attached: https://example.com/demo.png]")
        let warned = "Summarize this\n\n[Sent from HQ on Mac]\n\n--- Context Warnings ---\n- @file:missing.txt: not found"
        #expect(Hydration.displayContent(role: "user", content: .string(warned)) == "Summarize this")
    }

    @Test func attributionInsideThePersonsOwnWordsStaysWithAttachmentsToo() {
        for text in ["Demo\n\n[Sent from HQ on iPhone]\n\nmy own words",
                     "Demo\n\n[Sent from HQ on iPhone]\n\n[Image attached at: \(photo)]\nand then I said this",
                     "Demo\n\n[Sent from HQ on iPhone]\n(Hermes HQ: typed by me)\nmore",
                     "Demo\n\n[Sent from HQ on iPhone]\n\n--- Attached Context --- inline words"] {
            #expect(MessageOrigin.strippingSuffix(text) == text, "\(text)")
        }
    }

    @Test func autoNoteStaysInFrontOfTheAttribution() throws {
        let defaults = try #require(UserDefaults(suiteName: "origin-auto-\(UUID().uuidString)"))
        let scope = ConversationGuidance(account: "demo", profile: "default", session: "demo-session", defaults: defaults)
        let sent = try #require(MessageOrigin.apiText("Any news?", origin: MessageOrigin(kind: .iPhone), authority: true))
        let model = try #require(scope.modelText(sent))
        #expect(model.hasPrefix("[Hermes HQ Auto]"))
        #expect(model.hasSuffix("\n\nAny news?\n\n[Sent from HQ on iPhone]"))
        #expect(MessageOrigin.strippingSuffix(model).hasSuffix("\n\nAny news?"))
    }
}
