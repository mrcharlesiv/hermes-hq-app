import Foundation

/// Keep object keys and array indices distinct, even when a literal key looks like a path.
nonisolated struct OpenClawReviewPath: Hashable, Sendable {
    private enum Segment: Hashable, Sendable {
        case key(String)
        case index(Int)
    }
    private var segments: [Segment] = []

    init() {}

    func key(_ name: String) -> Self {
        var child = self
        child.segments.append(.key(name))
        return child
    }

    func index(_ number: Int) -> Self {
        var child = self
        child.segments.append(.index(number))
        return child
    }

    var label: String {
        guard !segments.isEmpty else { return "(root)" }
        var result = ""
        for segment in segments {
            switch segment {
            case .index(let number):
                result += "[\(number)]"
            case .key(let name):
                if !name.isEmpty, name.first?.isNumber != true,
                   name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "_-$".unicodeScalars.contains($0) }) {
                    if !result.isEmpty { result += "." }
                    result += name
                } else {
                    result += "[" + OpenClawEditorCompute.quoteJSONString(name) + "]"
                }
            }
        }
        return result
    }
}
