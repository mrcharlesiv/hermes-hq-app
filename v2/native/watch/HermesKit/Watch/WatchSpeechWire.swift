import Foundation

/// Hermes' Speech to Text over HTTP, as the iPhone calls it (`VoiceGateway.transcribe`, `MemoUploader.transcribeBody`;
/// hermes-agent `hermes_cli/web_routers/audio.py` `transcribe_audio_upload`):
///
///   POST /api/audio/transcribe?profile=<bot>   {"data_url": "data:<mime>;base64,…", "mime_type": "<mime>"}
///   → {"ok": true, "transcript": "…", "provider": "…"}   an empty transcript is "no speech", not an error
///   → 400 {"detail": "STT is disabled in config.yaml (stt.enabled: false)."} when Speech to Text is off
///
/// `GET /api/config?profile=<bot>` tells beforehand (`stt.enabled: false`), as the iPhone checks before it records.
nonisolated enum WatchSpeechWire {
    static let path = "/api/audio/transcribe"
    static let configPath = "/api/config"
    /// The iPhone's dictation recording (`DictationRecorder`): AAC in an M4A file.
    static let mime = "audio/x-m4a"
    /// Hermes refuses more than 25 MB; a watch take is far below it.
    static let timeout: TimeInterval = 45

    static func query(profile: String) -> [URLQueryItem] {
        profile.isEmpty ? [] : [URLQueryItem(name: "profile", value: profile)]
    }

    static func body(audio: Data, mime: String = mime) throws -> Data {
        let dataURL = "data:\(mime);base64," + audio.base64EncodedString()
        return try JSONSerialization.data(withJSONObject: ["data_url": dataURL, "mime_type": mime], options: [.sortedKeys])
    }

    /// The words from Hermes' answer, or why there are none.
    static func transcript(_ data: Data, status: Int) throws -> String {
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = (answer?["detail"] as? String) ?? (answer?["error"] as? String)
        if !(200..<300).contains(status) {
            if let detail, isSpeechToTextOff(detail) { throw WatchDictationFailure.speechToTextOff }
            switch WatchWire.failure(status: status, body: data) {
            case .signInExpired?: throw WatchDictationFailure.signInExpired
            case .unreachable?: throw WatchDictationFailure.unreachable
            default: break
            }
            if status == 413 { throw WatchDictationFailure.failed(WatchDictationFailure.tooLong) }
            throw WatchDictationFailure.failed(detail.map(trimmed) ?? "your gateway answered \(status).")
        }
        guard answer != nil else { throw WatchDictationFailure.failed("your gateway’s answer wasn’t understood.") }
        if answer?["ok"] as? Bool == false {
            if let detail, isSpeechToTextOff(detail) { throw WatchDictationFailure.speechToTextOff }
            throw WatchDictationFailure.failed(detail.map(trimmed) ?? "the gateway could not transcribe that.")
        }
        let words = ((answer?["transcript"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if words.isEmpty { throw WatchDictationFailure.noSpeech }
        return words
    }

    /// `stt.enabled` from the gateway's settings: false only when it says so (unknown counts as on, as on the iPhone).
    static func speechToTextEnabled(config data: Data) -> Bool {
        guard let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let stt = config["stt"] as? [String: Any], let enabled = stt["enabled"] as? Bool else { return true }
        return enabled
    }

    private static func isSpeechToTextOff(_ detail: String) -> Bool {
        let lower = detail.lowercased()
        return lower.contains("stt is disabled") || lower.contains("stt.enabled: false")
    }

    private static func trimmed(_ detail: String) -> String {
        let line = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.count > 160 ? String(line.prefix(160)) + "…" : line
    }
}
