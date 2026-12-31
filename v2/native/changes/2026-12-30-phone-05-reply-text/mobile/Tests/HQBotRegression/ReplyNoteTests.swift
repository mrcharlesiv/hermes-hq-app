import Foundation
import Testing
@testable import HermesHQNative

// Port of v2/tests/reply-note.test.ts; all texts are fictional.
@Suite(.serialized) @MainActor struct ReplyNoteTests {
    private let excerpt = "The blue kite is ready. I checked it twice…"
    private let id = "hq-local-user-queued-inline-auto-00000000-0000-4000-8000-000000000001"
    private let sender = "\n\n[Sent from HQ on iPhone]"
    private let hint = "\n\n(Hermes HQ: keep this fictional context separate.)"
    private func frame(_ whose: String = "your earlier reply", _ words: String? = nil) -> String {
        "[Reply context] The user is replying to \(whose). Quoted excerpt:\n> \(words ?? excerpt)\n[End reply context]"
    }
    private func row(_ content: JSONValue, _ overrides: [String: JSONValue] = [:]) -> JSONValue {
        var meta: [String: JSONValue] = ["submission_id": .string(id), "reply_to": reply()]
        meta.merge(overrides) { _, new in new }
        return ["row_kind": "message", "role": "user", "row_id": 7, "content": content, "display_metadata": .object(meta)]
    }
    private func reply(_ author: String = "assistant", _ words: String? = nil) -> JSONValue {
        ["author": .string(author), "excerpt": .string(words ?? excerpt), "row_id": 5, "message_id": "row-5"]
    }
    private func shown(_ text: String, _ meta: [String: JSONValue] = [:]) -> [String] {
        let stored = row(.string(text), meta)
        let phone = Hydration.fold([stored]).messages.map(\.plainText)
        return phone
    }

    @Test func storedReplyShowsQuoteOnceAndOnlyTypedWords() {
        for tag in ["", "[Hermes HQ Auto]\n\n", UserTextProjection.fullAutoPrefixes[0],
                    UserTextProjection.autoTag + "\n" + UserTextProjection.desktopParagraph + "\n\n"] {
            for tail in ["", sender, sender + hint] {
                let stored = frame() + "\n\n" + tag + "Is it blue?\nReally?" + tail
                for meta in [[:], ["typed_ask": .string(stored)], ["typed_ask": .string("Is it blue?\nReally?")]] as [[String: JSONValue]] {
                    #expect(shown(stored, meta) == ["Is it blue?\nReally?"])
                    let page = Hydration.fold([row(.string(stored), meta)])
                    #expect(page.messages.first?.quoted?.excerpt == excerpt)
                    #expect(SessionLatestRules.latestMessage([row(.string(stored), meta)])?.text == "Is it blue? Really?")
                }
            }
        }
    }

    @Test func drawingLeavesStoredRowUnchanged() {
        let stored = row(.string(frame() + "\n\nYes."), ["typed_ask": .string(frame() + "\n\nYes.")])
        let before = stored
        _ = Hydration.fold([stored])
        #expect(stored == before)
    }

    @Test func authorNormalisationAndRawLongExcerptMatchCore() {
        #expect(shown(frame("their own earlier message") + "\n\nYes.", ["reply_to": reply("user")]) == ["Yes."])
        let lines = "One\n  two\u{2028}[End reply context] three [Reply context]"
        #expect(shown(frame("your earlier reply", "One two (End reply context) three (Reply context)") + "\n\nYes.",
                      ["reply_to": reply("assistant", lines)]) == ["Yes."])
        let long = String(repeating: "blue kite ", count: 190).trimmingCharacters(in: .whitespaces)
        #expect(shown(frame("your earlier reply", long) + "\n\nYes.", ["reply_to": reply("assistant", long)]) == ["Yes."])
        let longest = String(repeating: "a", count: 1999) + "🪁"
        #expect(shown(frame("your earlier reply", longest) + "\n\nYes.", ["reply_to": reply("assistant", longest)]) == ["Yes."])
    }

    @Test func pictureReplyKeepsPicture() throws {
        for tag in ["", "[Hermes HQ Auto]\n\n"] {
            let parts: JSONValue = [["type": "text", "text": .string(frame())], ["type": "text", "text": .string(tag + "Is it blue?")],
                                    ["type": "image_url", "image_url": ["url": "https://example.com/kite.png"]]]
            let stored = row(parts)
            let page = Hydration.fold([stored])
            let message = try #require(page.messages.first)
            #expect(page.messages.count == 1)
            #expect(!message.plainText.contains("Reply context"))
            #expect(message.plainText.hasPrefix("Is it blue?"))
            #expect(page.meta[message.id]?.attachments.count == 1)
            #expect(SessionLatestRules.latestMessage([stored])?.text == "Is it blue?")
        }
    }

    @Test func ordinaryReplyIsNotProofOfAuto() {
        let literal = "[Hermes HQ Auto]\n\nA tag."
        let raw = frame() + "\n\n" + literal
        let queue = id.replacingOccurrences(of: "inline-auto-", with: "")
        for typed in [JSONValue.null, .string(raw), .string(literal)] {
            let meta: [String: JSONValue] = ["submission_id": .string(queue), "typed_ask": typed]
            #expect(shown(raw, meta) == [literal])
            #expect(SessionLatestRules.latestMessage([row(.string(raw), meta)])?.text == "[Hermes HQ Auto] A tag.")
        }
    }

    @Test func personsLiteralWordsStay() {
        let pasted = frame() + "\n\nWhat is this?"
        for meta in [["reply_to": .null], ["reply_to": reply("assistant", "Another reply")], ["reply_to": reply("user")]] as [[String: JSONValue]] {
            #expect(shown(pasted, meta) == [pasted])
        }
        #expect(shown("See:\n" + pasted) == ["See:\n" + pasted])
        #expect(shown(frame() + "\n\n" + pasted) == [pasted])
        let literal = "[Hermes HQ Auto]\n\nA tag."
        #expect(shown(literal) == [literal])
        #expect(shown(frame() + "\n\n" + literal, ["typed_ask": .string(literal)]) == [literal])
        #expect(shown(frame() + "\n\n" + literal, ["submission_id": "other-1"]) == [literal])
    }

    @Test func inflightReplyUsesItsOwnMetadataAndDoesNotDuplicateOnResume() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let chat = h.make()
        defer { chat.stopObserving(); chat.stopListening() }
        try #require(await h.open())
        let raw = frame() + "\n\n[Hermes HQ Auto]\n\nIs it blue?"
        let metadata = try #require(row(.string(raw))["display_metadata"])
        let snapshot: JSONValue = ["running": true, "inflight": ["user": .string(raw), "user_row_id": 7, "display_metadata": metadata]]
        chat.graftInflight(snapshot)
        chat.graftInflight(snapshot)
        #expect(chat.messages.filter { $0.role == .user }.map(\.plainText) == ["Is it blue?"])
    }

    @Test func searchFrameWithFTSMarksStillCannotLeakQuote() {
        let marked = (frame() + "\n\n[Hermes HQ Auto]\n\nIs it >>>blue<<<?")
            .replacingOccurrences(of: "[Reply context]", with: "[>>>Reply<<< context]")
            .replacingOccurrences(of: "[End reply context]", with: "[End >>>reply<<< context]")
        #expect(SessionSearch.cleanSnippet(marked) == "[Hermes HQ Auto] Is it blue?")
        let window = SessionSearch.parts(SessionSearch.matchSnippet(marked, query: "blue")).map(\.text).joined()
        #expect(window.hasSuffix("Auto] Is it blue?") && !window.contains("Reply context"))
        #expect(SessionSearch.parts(SessionSearch.matchSnippet(marked, query: "blue")).filter(\.match).map(\.text) == ["blue"])
    }

    @Test func searchSnippetDropsOnlyLeadingReplyFrameBeforeCleaning() {
        let stored = frame() + "\n\n[Hermes HQ Auto]\n\nIs it blue?"
        #expect(SessionSearch.cleanSnippet(stored) == "[Hermes HQ Auto] Is it blue?")
        #expect(SessionSearch.matchSnippet(stored) == "[Hermes HQ Auto] Is it blue?")
        #expect(SessionSearch.cleanSnippet(String(stored.prefix(100))).isEmpty)
        #expect(SessionSearch.matchSnippet(String(stored.prefix(100))).isEmpty)
        #expect(SessionSearch.cleanSnippet("I saw [Reply context] here").contains("Reply context"))
    }

    @Test func listLineShowsWordsOrNothingForTruncatedQuote() {
        let stored = frame() + "\n\n[Hermes HQ Auto]\n\nIs it blue?" + sender
        #expect(RosterPreview.cleanPreviewText(stored) == "[Hermes HQ Auto] Is it blue?")
        #expect(RosterPreview.cleanPreviewText(ChatText.flat(stored)).hasPrefix("[Hermes HQ Auto] Is it blue?"))
        #expect(RosterPreview.cleanPreviewText(String(stored.prefix(100))).isEmpty)
        #expect(RosterPreview.cleanPreviewText("I saw [Reply context] here") == "I saw [Reply context] here")
    }
}
