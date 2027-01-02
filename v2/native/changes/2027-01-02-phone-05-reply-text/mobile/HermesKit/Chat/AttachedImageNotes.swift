import Foundation

/// The queue compiler's image-caption bookkeeping, never a shape-only filter.
/// Shared by the phone, preview/search projection and watch; missing proof stays literal.
nonisolated enum AttachedImageNotes {
    static func project(_ source: String, submissionIDs: [String], imageCount: Int = 0) -> String {
        guard source.contains("[Attached to this message: "), Set(submissionIDs).count >= 2,
              submissionIDs.allSatisfy({ !$0.isEmpty }),
              source.firstMatch(of: #/(?m)^(?:@(?:file|folder):|MEDIA:)/#) == nil else { return source }
        let lines = source.components(separatedBy: "\n")
        var end = lines.count
        while end > 0, lines[end - 1].wholeMatch(of: #/\[(?:image|screenshot(?: detail=(?:low|high|auto))?)\]/#) != nil { end -= 1 }
        let placeholders = lines.count - end
        let refsEnd = end
        while end > 0, lines[end - 1].hasPrefix("@image:") || lines[end - 1].hasPrefix("[Image attached at: ") { end -= 1 }
        let refs = Array(lines[end..<refsEnd])
        guard placeholders == 0 || placeholders == refs.count else { return source }
        guard imageCount == 0 || refs.isEmpty || imageCount == refs.count else { return source }
        let images = max(imageCount, refs.count)
        guard images > 0 else { return source }
        while !refs.isEmpty, end > 0, lines[end - 1].isEmpty { end -= 1 }
        let body = lines[..<end].joined(separator: "\n")
        let suffix = String(source.dropFirst(body.count))
        let mixed = body.hasPrefix("[User message]\n") || body.hasPrefix("[Internal notification, not user input]\n")
        let boundaries = mixed
            ? body.matches(of: #/\n\n(?=\[(?:User message|Internal notification, not user input)\]\n)/#).map(\.range)
            : body.ranges(of: "\n\n")
        var parts: [String] = [], start = body.startIndex
        for boundary in boundaries {
            parts.append(String(body[start..<boundary.lowerBound]))
            start = boundary.upperBound
        }
        parts.append(String(body[start...]))
        var next = 1, offset = 0
        var cuts: [Range<String.Index>] = []
        for part in parts {
            let start = offset
            offset += part.count + 2
            if mixed && !part.hasPrefix("[User message]\n") { continue }
            guard let match = part.firstMatch(of: #/(?:\A|\n)\[Attached to this message: (image [1-9][0-9]*(?:, image [1-9][0-9]*)*)\]\z/#) else { continue }
            for name in match.1.components(separatedBy: ", ") {
                guard let number = Int(name.dropFirst(6)), number == next, next <= images else { return source }
                next += 1
            }
            let local = part.distance(from: part.startIndex, to: match.range.lowerBound)
            var at = body.index(body.startIndex, offsetBy: start + local)
            if at > body.startIndex, body[at] == "[" { at = body.index(before: at) }
            cuts.append(at..<body.index(body.startIndex, offsetBy: start + part.count))
        }
        guard !cuts.isEmpty, cuts.count <= Set(submissionIDs).count, next == images + 1 else { return source }
        var result = "", last = body.startIndex
        for cut in cuts {
            result += body[last..<cut.lowerBound]
            last = cut.upperBound
        }
        return result + String(body[last...]) + suffix
    }
}
