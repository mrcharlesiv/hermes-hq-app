// Talk turn timing end to end (docs/spec/3x-talk.md §4.5, #729). Runs one spoken turn against the stand-in gateway with
// a slow upgrade for the speech socket (a far gateway) and a reply whose first sentence runs on, once the old way
// (the speech socket opens when the reply's first words arrive, no cut at a comma) and once the new, and writes the
// app's own timing line of each turn to the file named by HQN_TALK_TIMING_OUT. Skipped unless that is set.

import XCTest

extension TalkEndToEndTests {
    @MainActor func testE40_TheTurnsTimingOldWayAndNew() throws {
        guard let out = ProcessInfo.processInfo.environment["HQN_TALK_TIMING_OUT"], !out.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_HQN_TALK_TIMING_OUT to time the turns")
        }
        let connect = Double(ProcessInfo.processInfo.environment["HQN_TALK_TIMING_CONNECT"] ?? "") ?? 1.2
        let start = Double(ProcessInfo.processInfo.environment["HQN_TALK_TIMING_START"] ?? "") ?? 0.5
        let runs = Int(ProcessInfo.processInfo.environment["HQN_TALK_TIMING_RUNS"] ?? "") ?? 2
        // One long opening with commas and no sentence end, then the rest.
        let reply = "Here is what I found about the build you asked about earlier, and the unit tests all pass on this machine, "
            + "but the lint step is slow today because the cache is cold. Everything else looks fine."
        var lines: [String] = []
        for variant in ["old", "new"] {
            for run in 1...runs {
                try account.control("/__fixture/voice", ["reset": true])
                try account.control("/__fixture/voice", ["transcript": "What is the plan for today", "transcribeDelay": 0.4,
                                                          "streamConnectDelay": connect, "streamStartDelay": start, "streamPace": 0.2])
                // The reply streams in pieces of three words, 0.15 s apart, as a model's deltas come.
                let words = reply.split(separator: " ").map(String.init)
                let pieces = stride(from: 0, to: words.count, by: 3).map { words[$0..<min($0 + 3, words.count)].joined(separator: " ") + " " }
                try account.control("/__fixture/plan", ["plans": [["replyDelay": 1.0, "chunks": pieces, "chunkDelay": 0.15]]])
                let flag = variant == "new" ? "YES" : "NO"
                let app = launch(["-HQDebugTalkPrepare", flag, "-HQDebugTalkFirstClause", flag], script: "say:1.5", speaks: true)
                openChat(app, "ivy")
                talk(app).tap()
                XCTAssertTrue(dockTitle(app).waitForExistence(timeout: 8))
                _ = titles(app, until: "Ivy is speaking", timeout: 40)
                XCTAssertTrue(waitForTitle(app, "Listening", timeout: 40), "back to Listening after the answer")
                let timing = probe(app)["timing"] as? String ?? ""
                XCTAssertTrue(timing.hasPrefix("talk timing:"), "the turn was timed (\(timing))")
                lines.append("\(variant) \(run): \(timing)")
                end(app)
                app.terminate()
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
}
