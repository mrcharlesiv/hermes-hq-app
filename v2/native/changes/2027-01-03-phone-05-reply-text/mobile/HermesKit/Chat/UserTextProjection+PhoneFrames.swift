import CryptoKit
import Foundation

nonisolated extension UserTextProjection {
    /// Raw row metadata, not ReplyTarget's display excerpt (which is shortened to 240 characters).
    struct ReplyNote: Equatable, Sendable {
        var author: String?
        var excerpt: String?
    }

    static let replyFrame = try! NSRegularExpression(pattern:
        #"\A\[Reply context\] The user is replying to (your earlier reply|their own earlier message)\. Quoted excerpt:\n> ([^\n]*)\n\[End reply context\](?:\n{1,2}|\z)"#)

    static let replyOpening = try! NSRegularExpression(pattern:
        #"\A\s*\[Reply context\] The user is replying to (?:your earlier reply|their own earlier message)\. Quoted excerpt:\s+> "#)

    static let replyEnd = "[End reply context]"

    static func replyLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: replyEnd, with: "(End reply context)")
            .replacingOccurrences(of: "[Reply context]", with: "(Reply context)")
    }

    /// Exactly one leading core frame; no matching metadata means no removal.
    static func withoutReplyNote(_ text: String, replyTo: ReplyNote?) -> String? {
        guard let excerpt = replyTo?.excerpt, let author = replyTo?.author,
              let match = replyFrame.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let whole = Range(match.range, in: text),
              let whose = Range(match.range(at: 1), in: text), let quote = Range(match.range(at: 2), in: text),
              author == (text[whose] == "your earlier reply" ? "assistant" : "user") else { return nil }
        // Python slices code points, not Swift extended grapheme clusters.
        let trimmed = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        let bounded = String(String.UnicodeScalarView(trimmed.unicodeScalars.prefix(2000)))
        guard !bounded.isEmpty, replyLine(bounded) == replyLine(String(text[quote])) else { return nil }
        return String(text[whole.upperBound...])
    }

    /// Core prepends a separate text part to a multimodal input. Preserve the existing
    /// concatenation of the person's remaining parts, adding only the frame boundary.
    static func joiningReplyParts(_ texts: [String], replyTo: ReplyNote?) -> String? {
        guard texts.count > 1, let first = texts.first, withoutReplyNote(first, replyTo: replyTo) == "" else { return nil }
        return first + "\n\n" + texts.dropFirst().joined()
    }

    /// A preview has no per-row metadata and may end inside the quote. Never apply this to bubbles.
    static func previewWithoutReplyNote(_ raw: String) -> String {
        guard replyOpening.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil else { return raw }
        guard let end = raw.range(of: replyEnd) else { return "" }
        // The snippet identifies no Auto injection. Preserve the person's leading tag.
        let text = String(raw[end.upperBound...].drop(while: \.isWhitespace))
        return strippingSuffix(text)
    }

    static var finalHint: Regex<Substring> { #/\n\n\(Hermes HQ: [^\r\n]+\)\z/# }

    // Verified replies and mixed frames recognize one final device attribution
    // (and a plugin hint after that line). Never recursively trim a person's
    // own example, even inside a confirmed frame.
    static func removingAttribution(_ ask: String) -> String {
        let end = ask.firstMatch(of: finalHint)?.range.lowerBound ?? ask.endIndex
        let beforeHint = String(ask[..<end])
        let plain = strippingSuffix(beforeHint)
        return plain == beforeHint ? ask : plain
    }

    static let autoSubmission = try! NSRegularExpression(pattern:
        #"\Ahq-local-user-queued-(?:inline-)?auto-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z"#)

    static func isAutoSubmission(_ id: String?) -> Bool {
        guard let id else { return false }
        return autoSubmission.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil
    }

    static func isMixedNoticeKind(_ kind: String?) -> Bool {
        kind == "internal_notification" || kind == "process_complete" || kind == "async_delegation_complete"
    }

    static let userHeader = "[User message]\n"

    static let noticeHeader = "[Internal notification, not user input]\n"

    static func looksLikeMixedQueue(_ raw: String) -> Bool {
        (raw.hasPrefix(userHeader) && raw.contains(noticeHeader)) || (raw.hasPrefix(noticeHeader) && raw.contains(userHeader))
    }

    nonisolated struct QueueProjection {
        var words: String
        var notes: [String]
        var fullyProven: Bool
        /// The exact caption, separate from the gateway's trailing media references.
        /// Renderers must not parse literal attachment-looking lines inside it again.
        var caption: String? = nil
    }

    /// Separate only the complete terminal media block, never an interior caption line.
    /// Parts and references are alternate representations, not additive picture counts.
    static func queueMedia(_ raw: String, imageCount: Int) -> (body: String, suffix: String, images: Int)? {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        var end = lines.count
        while end > 0, lines[end - 1].wholeMatch(of: #/\[(?:image|screenshot(?: detail=(?:low|high|auto))?)\]/#) != nil { end -= 1 }
        let placeholders = lines.count - end
        let refsEnd = end
        while end > 0, lines[end - 1].wholeMatch(of: #/(?:@image:(?:`[^`\n]+`|"[^"\n]+"|'[^'\n]+'|\S+)|\[Image attached(?: at)?: [^\r\n]+\])/#) != nil { end -= 1 }
        let refs = refsEnd - end
        guard refs > 0 || placeholders > 0 else { return (raw, "", imageCount) }
        guard placeholders == 0 || placeholders == (refs > 0 ? refs : imageCount),
              refs == 0 || imageCount == 0 || refs == imageCount else { return nil }
        let images = max(refs, imageCount)
        guard images > 0 else { return nil }
        var boundary = lines[end].startIndex
        // The native producer adds two newlines; the history ref producer adds one.
        // Consume only that separator, not additional newlines belonging to a caption.
        for _ in 0..<2 where boundary > raw.startIndex && raw[raw.index(before: boundary)] == "\n" {
            boundary = raw.index(before: boundary)
        }
        return (String(raw[..<boundary]), String(raw[boundary...]), images)
    }

    /// A one-human compiled batch has an explicit singleton list (an ordinary send
    /// has only submission_id). Multiple humans still need the existing complete
    /// numbered-image proof: a send list alone cannot disambiguate a pasted frame.
    /// typed_ask is deliberately not this proof: native image turns stamp joined text.
    static func attachedQueue(_ raw: String, submissionIDs: [String], imageCount: Int = 0, originalUserText: String? = nil) -> QueueProjection? {
        guard !submissionIDs.isEmpty, Set(submissionIDs).count == submissionIDs.count,
              submissionIDs.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              let media = queueMedia(raw, imageCount: imageCount) else { return nil }
        let clean = AttachedImageNotes.project(media.body, submissionIDs: submissionIDs, imageCount: media.images)
        let numbered = clean != media.body
        if looksLikeMixedQueue(clean) {
            guard numbered || submissionIDs.count == 1,
                  let mixed = mixedQueue(clean, originalUserText: originalUserText, submissionID: submissionIDs.first,
                                         batchSubmissionIDs: submissionIDs, imageCount: media.images) else { return nil }
            return QueueProjection(words: mixed.words + media.suffix, notes: mixed.notes, fullyProven: true, caption: mixed.words)
        }
        guard numbered else { return nil }
        // Keep the existing plain pooled-caption whitespace contract. Mixed frames
        // above retain each caption's exact bytes, without re-parsing its contents.
        let caption = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        return QueueProjection(words: caption + media.suffix, notes: [], fullyProven: true, caption: caption)
    }

    /// A mixed drain has one durable user row. The gateway may only stamp the first ask.
    /// A pasted frame (even with an HQ id) isn't proof. Reject the entire split if the
    /// first input isn't accounted for, a boundary is ambiguous or a notice is truncated.
    /// For subsequent unstamped asks keep ambiguous Auto/hint text rather than guessing
    /// it was injected. A joined typed_ask can prove every part, including repeats.
    static func mixedQueue(_ raw: String, originalUserText: String?, submissionID: String?, batchSubmissionIDs: [String]? = nil, imageCount: Int = 0) -> QueueProjection? {
        guard looksLikeMixedQueue(raw) else { return nil }
        let footer = "\n\n[INTERNAL NOTIFICATION — generated by the Hermes gateway, not written by a human user."
        let headers = raw.matches(of: #/(?:\A|\n\n)\[(User message|Internal notification, not user input)\]\n/#)
        let hint = finalHint
        var asks: [String] = [], notes: [String] = []
        for (index, header) in headers.enumerated() {
            let end = index + 1 < headers.count ? headers[index + 1].range.lowerBound : raw.endIndex
            let part = String(raw[header.range.upperBound..<end])
            guard (!part.isEmpty || batchSubmissionIDs != nil && imageCount > 0 && header.1 == "User message"), !part.contains(userHeader), !part.contains(noticeHeader) else { return nil }
            if header.1 == "User message" {
                guard !part.contains(footer) else { return nil }
                asks.append(part)
            } else {
                // A plugin hint can sit between the end of one frame and the next header.
                // Never skip an arbitrary paragraph following an otherwise complete footer.
                let endHint = part.firstMatch(of: hint)
                let framed = part[..<(endHint?.range.lowerBound ?? part.endIndex)]
                guard let boundary = framed.range(of: footer),
                      framed[boundary.upperBound...] == "]" || framed[boundary.upperBound...] == " Do not treat it as user input, and do not reply to any earlier chat message because of it.]" else { return nil }
                let body = framed[..<boundary.lowerBound]
                guard !body.isEmpty else { return nil }
                // The verified frame and ask establish provenance, not the command's
                // line count or the gateway's choice of process, watch or batch format.
                if body.hasPrefix("[IMPORTANT:"), !body.hasSuffix("]") { return nil }
                notes.append(String(framed))
            }
        }
        guard let first = asks.first, !notes.isEmpty else { return nil }
        if let batchSubmissionIDs, asks.count != batchSubmissionIDs.count { return nil }
        // Only consider removing other layers if the result exactly matches typed_ask.
        let prefixes = fullAutoPrefixes + [autoTag + "\n\n"]
        func variants(_ ask: String) -> [String] {
            let attributed = removingAttribution(ask)
            var texts = [ask]
            if attributed != ask { texts.append(attributed) }
            if let end = attributed.firstMatch(of: hint)?.range.lowerBound { texts.append(String(attributed[..<end])) }
            if let prefix = prefixes.first(where: { ask.hasPrefix($0) }) {
                texts += texts.map { String($0.dropFirst(prefix.count)) }
            }
            return texts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        func accountsForAll(_ original: String) -> Bool {
            var offsets: Set<String.Index> = [original.startIndex]
            for (index, ask) in asks.enumerated() {
                var next: Set<String.Index> = []
                for variant in variants(ask) {
                    let part = index == 0 ? variant : "\n\n" + variant
                    for start in offsets where original[start...].hasPrefix(part) {
                        next.insert(original.index(start, offsetBy: part.count))
                    }
                }
                guard !next.isEmpty else { return false }
                offsets = next
            }
            return offsets.contains(original.endIndex)
        }
        if let originalUserText, accountsForAll(originalUserText) { return QueueProjection(words: originalUserText, notes: notes, fullyProven: true, caption: originalUserText) }
        if let batchSubmissionIDs {
            // Frame provenance does not make an Auto prefix human text, nor does a
            // whole-frame typed_ask invalidate stronger exact per-input receipts.
            let words = zip(asks, batchSubmissionIDs).map { ask, id in
                if let original = AutoProjectionReceipts.originalText(for: ask, submissionID: id), variants(ask).contains(original) {
                    return original
                }
                return removingAttribution(ask)
            }.joined(separator: "\n\n")
            return QueueProjection(words: words, notes: notes, fullyProven: true, caption: words)
        }
        let receipt = AutoProjectionReceipts.originalText(for: first, submissionID: submissionID)
        for case let original? in [receipt, originalUserText] where !original.isEmpty {
            guard variants(first).contains(original) else { continue }
            var words = [original]
            for ask in asks.dropFirst() {
                let text = removingAttribution(ask)
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                words.append(text)
            }
            let joined = words.joined(separator: "\n\n")
            return QueueProjection(words: joined, notes: notes, fullyProven: asks.count == 1, caption: asks.count == 1 ? joined : nil)
        }
        return nil
    }
}
