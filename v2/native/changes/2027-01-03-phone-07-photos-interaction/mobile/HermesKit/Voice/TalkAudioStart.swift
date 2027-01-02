import Foundation

/// Startup owns audio readiness, not a take: no listener/socket is created until this finishes. The session is
/// configured once; only the engine is rebuilt when HFP has not supplied a usable format or samples yet.
@MainActor enum TalkAudioStart {
    static func run(activate: () async throws -> Void, start: () async throws -> Void,
                    settle: () async throws -> Void = { try await Task.sleep(for: .milliseconds(750)) }) async throws {
        try Task.checkCancellation()
        try await activate()
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                try await start()
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch TalkCaptureError.busy {
                throw TalkCaptureError.busy
            } catch {
                guard attempt < 2 else { throw error }
                let diagnostic = "microphone startup retry \(attempt + 1): \(TalkEngineCapture.describe(error))"
                VoiceEvents.note(diagnostic)
                AppLog.note("voice", diagnostic)
                // Bounded settling (1.5 s total) yields the audio queue to route/configuration notifications.
                try await settle()
            }
        }
    }

    nonisolated static func failure(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "HQ.TalkAudioStart", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
