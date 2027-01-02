import Foundation

extension MarketAgent {
    /// Hermes PluginDecl defaults an omitted flag to whether a validated revision was supplied.
    /// An explicit null or malformed revision needs a new catalog read before a full install.
    nonisolated static func plugins(_ value: JSONValue?) -> (lines: [Line], complete: Bool) {
        guard let value else { return ([], true) }
        guard let rows = value.array else { return ([], false) }
        var complete = true
        let lines = rows.compactMap { item -> Line? in
            guard let name = item["name"]?.nonEmptyString ?? item["slug"]?.nonEmptyString else {
                complete = false
                return nil
            }
            let ref: String? = item["ref"]?.string.flatMap { raw in
                raw.wholeMatch(of: /[0-9a-f]{40}/) != nil ? raw : nil
            }
            let badRef = item["ref"] != nil && ref == nil
            let required: Bool? = item["required"] == nil && !badRef ? ref != nil : item["required"]?.bool
            if badRef || required == nil { complete = false }
            let status = required.map { $0 ? hqText("Required") : hqText("Optional") } ?? hqText("Requirement unknown")
            let notes = [item["description"]?.nonEmptyString, ref].compactMap { $0 }
            return Line(title: name, detail: hqText("Plugin") + " · " + status,
                        note: notes.isEmpty ? nil : notes.joined(separator: "\n"))
        }
        return (lines, complete)
    }
}
