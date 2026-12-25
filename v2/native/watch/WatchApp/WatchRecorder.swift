import AVFAudio
import Foundation

/// Hermes dictation on the watch: the watch records the microphone (AAC in M4A, as the iPhone's `DictationRecorder`),
/// reports its level every tenth of a second through `WatchSilenceDetector`, and the gateway's Speech to Text turns the
/// take into words (`WatchSpeechWire`). watchOS has no Speech framework, so there are no words as you speak.
@MainActor final class RecordingWatchDictationEngine: WatchDictationEngine {
    typealias Transcribe = @MainActor (Data, String) async throws -> String

    /// The longest take. Its end closes capture; the controller retains a draft when auto-send is off.
    static let longest: TimeInterval = 60
    static let tick: TimeInterval = 0.1
    /// The gateway's setting is asked while recording; a slow answer is taken as "on" after this long.
    static let checkLimit: Duration = .seconds(2)

    private let transcribeAudio: Transcribe
    private let speechToTextEnabled: @MainActor () async -> Bool?
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID().uuidString).m4a")
    private var recorder: AVAudioRecorder?
    /// The audio session is ours from `prepare` until the first stop or transcribe; deactivated once, never twice.
    private var sessionActive = false
    /// The take has been handed to `transcribe` (or stopped): it ends once.
    private var ended = false

    init(transcribe: @escaping Transcribe, speechToTextEnabled: @escaping @MainActor () async -> Bool?) {
        self.transcribeAudio = transcribe
        self.speechToTextEnabled = speechToTextEnabled
    }

    func prepare() async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw WatchDictationFailure.microphoneOff }
        // The recording starts at once: the gateway's Speech to Text setting is asked alongside (`verify`), not before.
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            sessionActive = true
            let recorder = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48000
            ])
            recorder.isMeteringEnabled = true
            guard recorder.record() else { throw WatchDictationFailure.recordingFailed("didn’t start.") }
            self.recorder = recorder
        } catch let failure as WatchDictationFailure {
            stop()
            throw failure
        } catch {
            stop()
            throw WatchDictationFailure.recordingFailed("didn’t start.")
        }
    }

    /// As the iPhone does before it records: no recording when Speech to Text is off (unknown counts as on). Asked
    /// while the microphone already records; when the answer is no, the take ends and is deleted.
    func verify() async throws {
        if await enabledWithinLimit() == false {
            stop()
            throw WatchDictationFailure.speechToTextOff
        }
    }

    private func enabledWithinLimit() async -> Bool? {
        let check = Task { await speechToTextEnabled() }
        let timer = Task { try? await Task.sleep(for: Self.checkLimit); check.cancel() }
        defer { timer.cancel() }
        let answer = await check.value
        return check.isCancelled ? nil : answer
    }

    func events() -> AsyncStream<WatchDictationEvent> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                var detector = WatchSilenceDetector()
                var elapsed: TimeInterval = 0
                while !Task.isCancelled, elapsed < Self.longest {
                    try? await Task.sleep(for: .milliseconds(Int(Self.tick * 1000)))
                    guard !Task.isCancelled else { break }
                    guard let recorder = self?.recorder, recorder.isRecording else { break }
                    recorder.updateMeters()
                    elapsed += Self.tick
                    guard let event = detector.feed(decibels: Double(recorder.averagePower(forChannel: 0)), seconds: Self.tick) else { break }
                    continuation.yield(event)
                    if event == .noSpeech { break }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func transcribe() async throws -> String {
        // Once: a second call (or one after `stop`) has no recording to send.
        guard !ended else { throw WatchDictationFailure.notSent }
        ended = true
        recorder?.stop()
        recorder = nil
        deactivate()
        defer { try? FileManager.default.removeItem(at: file) }
        guard let audio = try? Data(contentsOf: file), !audio.isEmpty else { throw WatchDictationFailure.notSent }
        return try await transcribeAudio(audio, WatchSpeechWire.mime)
    }

    func stop() {
        ended = true
        recorder?.stop()
        recorder?.deleteRecording()
        recorder = nil
        try? FileManager.default.removeItem(at: file)
        deactivate()
    }

    private func deactivate() {
        guard sessionActive else { return }
        sessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

#if DEBUG
/// DEBUG `-WatchDictationFail speechToTextOff|noSpeech|microphoneOff|unreachable`: the demo take ends the way a real one
/// would, for screenshots of the messages.
@MainActor struct FailingDemoDictationEngine: WatchDictationEngine {
    let failure: WatchDictationFailure

    static func from(_ arguments: [String]) -> FailingDemoDictationEngine? {
        guard let flag = arguments.firstIndex(of: "-WatchDictationFail"), arguments.indices.contains(flag + 1) else { return nil }
        let failure: WatchDictationFailure? = switch arguments[flag + 1] {
        case "speechToTextOff": .speechToTextOff
        case "noSpeech": .noSpeech
        case "microphoneOff": .microphoneOff
        case "unreachable": .unreachable
        default: nil
        }
        return failure.map(FailingDemoDictationEngine.init(failure:))
    }

    func prepare() async throws {
        if failure == .microphoneOff || failure == .speechToTextOff {
            try await Task.sleep(for: .milliseconds(300))
            throw failure
        }
    }

    func events() -> AsyncStream<WatchDictationEvent> {
        AsyncStream { continuation in
            let task = Task {
                if failure == .noSpeech {
                    for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(100)); continuation.yield(.waiting(0.05)) }
                    continuation.yield(.noSpeech)
                } else {
                    for tick in 0..<10 {
                        try? await Task.sleep(for: .milliseconds(100))
                        continuation.yield(.speech(0.4 + abs(sin(Double(tick))) * 0.5))
                    }
                    for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(100)); continuation.yield(.silence(0.1)) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func transcribe() async throws -> String {
        try await Task.sleep(for: .milliseconds(800))
        throw failure
    }
}
#endif
