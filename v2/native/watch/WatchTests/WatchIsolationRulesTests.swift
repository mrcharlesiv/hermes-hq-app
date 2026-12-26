import Foundation
import Testing

// #1149: every `WCSession.sendMessage` of the watch lives in `WatchLinkTransport` (WatchLink.swift), whose handlers are
// `@Sendable` and `nonisolated`. WatchConnectivity calls them on its own queue; a handler written anywhere else in this
// target is a `@MainActor` closure by default and traps there (it killed the app on a real watch, and no simulator test
// shows it). This test reads the sources, so a new call elsewhere fails the build's tests instead of a watch.

@Suite("Only WatchLinkTransport calls sendMessage") struct WatchIsolationRulesTests {
    /// The lines (1-based, file name) of code that call `sendMessage(` outside `allowed`, comments left out.
    static func offenders(in files: [(name: String, text: String)], allowedFile: String, allowedFrom: String, allowedTo: String) -> [String] {
        var found: [String] = []
        for file in files {
            let lines = file.text.components(separatedBy: "\n")
            let from = lines.firstIndex { $0.hasPrefix(allowedFrom) }
            let to = lines.firstIndex { $0.hasPrefix(allowedTo) }
            for (index, line) in lines.enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"), code.contains("sendMessage(") else { continue }
                if file.name == allowedFile, let from, let to, (from..<to).contains(index) { continue }
                found.append("\(file.name):\(index + 1)")
            }
        }
        return found
    }

    @Test func noCallOutsideTheTransportEnum() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("WatchApp")
        let names = try FileManager.default.contentsOfDirectory(atPath: app.path).filter { $0.hasSuffix(".swift") }
        #expect(names.contains("WatchLink.swift"))
        let files = try names.map { (name: $0, text: try String(contentsOf: app.appendingPathComponent($0), encoding: .utf8)) }
        let found = Self.offenders(in: files, allowedFile: "WatchLink.swift", allowedFrom: "nonisolated enum WatchLinkTransport", allowedTo: "nonisolated enum WatchRelayError")
        #expect(found.isEmpty, "sendMessage( outside WatchLinkTransport: \(found)")
        // The transport does send (the scan looks at the right file).
        let link = try #require(files.first { $0.name == "WatchLink.swift" })
        #expect(link.text.components(separatedBy: "sendMessage(").count - 1 >= 4)
    }

    @Test func theScannerFindsACallAnywhereElse() {
        let transport = "nonisolated enum WatchLinkTransport {\n    static func a() { session.sendMessage(x) }\n}\nnonisolated enum WatchRelayError {\n}\n"
        let clean = Self.offenders(in: [(name: "WatchLink.swift", text: transport)], allowedFile: "WatchLink.swift", allowedFrom: "nonisolated enum WatchLinkTransport", allowedTo: "nonisolated enum WatchRelayError")
        #expect(clean.isEmpty)
        let outside = transport + "func b() { WCSession.default.sendMessage(y, replyHandler: nil) }\n"
        #expect(Self.offenders(in: [(name: "WatchLink.swift", text: outside)], allowedFile: "WatchLink.swift", allowedFrom: "nonisolated enum WatchLinkTransport", allowedTo: "nonisolated enum WatchRelayError") == ["WatchLink.swift:6"])
        #expect(Self.offenders(in: [(name: "WatchChatView.swift", text: "session.sendMessage(z)\n")], allowedFile: "WatchLink.swift", allowedFrom: "nonisolated enum WatchLinkTransport", allowedTo: "nonisolated enum WatchRelayError") == ["WatchChatView.swift:1"])
        #expect(Self.offenders(in: [(name: "A.swift", text: "// session.sendMessage(z)\n/// `sendMessage(` is\n")], allowedFile: "WatchLink.swift", allowedFrom: "x", allowedTo: "y").isEmpty)
    }
}
