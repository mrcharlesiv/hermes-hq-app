import Foundation

/// What the microphone heard, a tenth of a second at a time.
nonisolated enum WatchDictationEvent: Equatable, Sendable {
    /// Speech, with its level (0…1) for the waveform.
    case speech(Double)
    /// Quiet after speech, for this long: `WatchSilenceCountdown.total` seconds of it send the words.
    case silence(TimeInterval)
    /// Nothing said yet, with the level (0…1): the waveform moves, nothing counts down.
    case waiting(Double)
    /// Nothing was said for `WatchSilenceDetector.noSpeechLimit`: the take ends with "No Speech Detected".
    case noSpeech
}

/// The watch UI consumes levels/silence, not a recorder or server API. The demo simulates both; the live engine
/// (`WatchApp/WatchRecorder.swift`) records and asks the gateway's Speech to Text.
@MainActor protocol WatchDictationEngine {
    /// Before the first event: the microphone permission, the recorder. Throws `WatchDictationFailure`.
    func prepare() async throws
    /// Checked while the recording already runs (the gateway's Speech to Text setting): the take must not wait for
    /// the answer, or the first words are lost. Throws `WatchDictationFailure`; the take is then stopped.
    func verify() async throws
    func events() -> AsyncStream<WatchDictationEvent>
    /// The words, after the recording stopped. Throws `WatchDictationFailure`.
    func transcribe() async throws -> String
    /// Cancelled: the recording stops and is deleted.
    func stop()
}

extension WatchDictationEngine {
    func prepare() async throws {}
    func verify() async throws {}
    func stop() {}
}

@MainActor struct DemoWatchDictationEngine: WatchDictationEngine {
    /// Auto-Send After Silence off: the quiet after the simulated words goes on (up to the longest take) and nothing
    /// is sent until the person taps Send.
    var autoSend = true

    func events() -> AsyncStream<WatchDictationEvent> {
        AsyncStream { continuation in
            let task = Task {
                do {
                    for tick in 0..<30 {
                        try await Task.sleep(for: .milliseconds(100))
                        continuation.yield(.speech(0.35 + abs(sin(Double(tick))) * 0.6))
                    }
                    // Enough quiet for the grace period and the ring, a little more; or as long as a take may last.
                    for _ in 0..<(autoSend ? Int((WatchSilenceCountdown.total + 0.5) * 10) : 600) {
                        try await Task.sleep(for: .milliseconds(100))
                        continuation.yield(.silence(0.1))
                    }
                    continuation.finish()
                } catch { continuation.finish() }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    func transcribe() async throws -> String {
        try await Task.sleep(for: .milliseconds(1500))
        return "Add a picnic stop to the plan."
    }
}

/// The quiet after the words, as the ring around Send shows it. Pure: the events (a tenth of a second each) say how
/// long it has been quiet; the wall times only draw the ring smoothly between them.
///
/// The first `grace` seconds of quiet (a breath, a pause between words) fill nothing. Then the ring fills in
/// `fill` seconds, evenly, and `total` seconds of quiet send the take. Speech empties the ring in `resetDuration`
/// (it runs back, it doesn't jump).
nonisolated struct WatchSilenceCountdown: Equatable, Sendable {
    static let grace: TimeInterval = 0.7
    static let fill: TimeInterval = 2.0
    static let total: TimeInterval = grace + fill
    static let resetDuration: TimeInterval = 0.2

    private(set) var silence: TimeInterval = 0
    /// When the quiet began (the first quiet event's start); nil while there is speech or nothing counts yet.
    private(set) var startedAt: Date?
    /// A reset in progress: the ring's fill when speech came back, and when.
    private var resetFrom = 0.0
    private var resetAt: Date?

    /// The ring's fill by the events alone (0...1), as of the last one.
    var progress: Double { min(1, max(0, (silence - Self.grace) / Self.fill)) }
    var shouldSend: Bool { silence >= Self.total - 0.0001 }

    mutating func apply(_ event: WatchDictationEvent, at now: Date = .now) {
        switch event {
        case .speech, .waiting, .noSpeech:
            if startedAt != nil {
                resetFrom = progress(at: now)
                resetAt = resetFrom > 0 ? now : nil
            }
            silence = 0
            startedAt = nil
        case .silence(let seconds):
            if startedAt == nil {
                startedAt = now.addingTimeInterval(-max(0, seconds))
                resetAt = nil
            }
            silence += max(0, seconds)
        }
    }

    /// The ring's fill at a moment, for drawing every frame: it follows the clock from when the quiet began, so it
    /// grows evenly, not in a step per reading; after speech it runs back to empty.
    func progress(at date: Date) -> Double {
        if let startedAt {
            return min(1, max(0, (date.timeIntervalSince(startedAt) - Self.grace) / Self.fill))
        }
        if let resetAt, resetFrom > 0 {
            return max(0, resetFrom * (1 - date.timeIntervalSince(resetAt) / Self.resetDuration))
        }
        return 0
    }

    /// The ring is drawn (or still emptying) at this moment.
    func isActive(at date: Date) -> Bool { progress(at: date) > 0 }
}

/// Speech or quiet from the microphone's level (`AVAudioRecorder.averagePower`, dBFS), a reading at a time. Pure, so
/// sequences of levels are tested without a microphone.
///
/// The quiet level of the room is followed (`floor`). Speech starts when `speechReadings` readings in a row are
/// `margin` dB above it (and above `minimumSpeech`), and lasts while readings stay `holdMargin` dB above it: one
/// threshold to get in, a lower one to stay, so softer syllables don't end a sentence. A short dip in the middle of
/// speech (`hangover`) still counts as speech; the quiet, and the ring's grace period, begin after it.
///
/// The floor never rises during speech or the hangover. In quiet it rises (`floorRise` dB a second) only after
/// `floorRiseDelay` of unbroken quiet, and only from readings near it, so a fan turning on is followed but a long
/// sentence of quiet syllables can't drag it up. At the start it is the lowest reading of the first `startup`
/// seconds, never above `startCeiling`, so a person who speaks at once doesn't set the floor to their voice. Until the
/// first speech nothing counts down; after `noSpeechLimit` without speech the take ends.
nonisolated struct WatchSilenceDetector: Equatable, Sendable {
    static let margin = 12.0
    /// Speech already begun is kept at this margin over the floor.
    static let holdMargin = 6.0
    static let minimumSpeech = -45.0
    static let minimumHold = -48.0
    static let noSpeechLimit: TimeInterval = 8
    /// Readings in a row above the speech level before it counts as speech: one loud reading (a tap on the table, a
    /// cough, a door) is not a word and doesn't empty the ring.
    static let speechReadings = 2
    /// How fast the quiet level may rise while quiet (dB a second): a fan turning on doesn't count as speech for long.
    static let floorRise = 2.0
    /// Quiet readings within this many dB of the floor may raise it.
    static let floorRiseBand = 8.0
    /// Unbroken quiet needed before the floor may rise.
    static let floorRiseDelay: TimeInterval = 1.0
    /// A dip this long (or shorter) in the middle of speech is still speech.
    static let hangover: TimeInterval = 0.3
    static let startup: TimeInterval = 0.5
    static let startCeiling = -40.0

    private(set) var floor: Double?
    private(set) var heardSpeech = false
    private(set) var waited: TimeInterval = 0
    private var ended = false
    private var speechRun = 0
    private var inSpeech = false
    private var hangoverLeft: TimeInterval = 0
    private var quietTime: TimeInterval = 0
    private var elapsed: TimeInterval = 0

    /// dBFS → 0…1 for the waveform: -50 dB and below is flat, -10 dB and above is full.
    static func level(_ decibels: Double) -> Double {
        guard decibels.isFinite else { return 0 }
        return min(1, max(0, (decibels + 50) / 40))
    }

    mutating func feed(decibels: Double, seconds: TimeInterval) -> WatchDictationEvent? {
        guard !ended else { return nil }
        let db = decibels.isFinite ? decibels : -160
        let level = Self.level(db)
        var quiet = floor ?? min(db, Self.startCeiling)
        let starting = elapsed < Self.startup - 0.0001
        elapsed += seconds
        // Lower at once, but not in the middle of speech; the start takes the lowest reading.
        if db < quiet, starting || !inSpeech { quiet = db }
        let enters = db >= max(quiet + Self.margin, Self.minimumSpeech)
        let holds = db >= max(quiet + Self.holdMargin, Self.minimumHold)

        if inSpeech {
            if holds {
                hangoverLeft = Self.hangover
            } else if hangoverLeft > 0.0001 {
                hangoverLeft -= seconds
            } else {
                inSpeech = false
                speechRun = 0
            }
        }
        if inSpeech {
            floor = quiet
            quietTime = 0
            return .speech(level)
        }
        speechRun = enters ? speechRun + 1 : 0
        if enters { quietTime = 0 } else { quietTime += seconds }
        if !starting, quietTime >= Self.floorRiseDelay, db >= quiet, db < quiet + Self.floorRiseBand {
            quiet = min(db, quiet + Self.floorRise * seconds)
        }
        floor = quiet
        if speechRun >= Self.speechReadings {
            inSpeech = true
            heardSpeech = true
            hangoverLeft = Self.hangover
            return .speech(level)
        }
        // A single loud reading counts as the quiet it was (or the waiting, before the first word).
        if heardSpeech { return .silence(seconds) }
        return wait(level, seconds)
    }

    private mutating func wait(_ level: Double, _ seconds: TimeInterval) -> WatchDictationEvent {
        waited += seconds
        if waited >= Self.noSpeechLimit - 0.0001 {
            ended = true
            return .noSpeech
        }
        return .waiting(level)
    }
}

/// Why a dictation ended without words, in the iPhone's words (`DictationController`).
nonisolated enum WatchDictationFailure: Error, Equatable, Sendable {
    case speechToTextOff
    case noSpeech
    case microphoneOff
    case unreachable
    case signInExpired
    case notSent
    /// The recorder didn't start or stopped.
    case recordingFailed(String)
    /// Hermes answered but gave no words.
    case failed(String)

    var title: String {
        switch self {
        case .speechToTextOff: "Voice Unavailable"
        case .noSpeech: "No Speech Detected"
        case .microphoneOff: "Microphone Access Is Off"
        case .signInExpired: "Signed Out"
        case .notSent, .recordingFailed: "Voice Recording Failed"
        case .unreachable, .failed: "Voice Transcription Failed"
        }
    }

    var message: String {
        switch self {
        case .speechToTextOff:
            "Speech to Text is off on your gateway. Turn it on in Settings › Voice › Speech to Text on your iPhone, then try again."
        case .noSpeech: "Try recording again."
        case .microphoneOff: "Turn on Microphone for HQ in Settings › Privacy & Security on your Apple Watch to dictate."
        case .signInExpired: "Open HQ on your iPhone, then try again."
        case .unreachable: "Couldn’t reach your gateway. Check your connection and try again."
        case .notSent: "Nothing was recorded."
        case .recordingFailed(let reason): "The microphone \(reason) Try again."
        // The gateway's own sentence is for its operator, not for a wrist: the iPhone's plain one instead.
        case .failed(let reason):
            reason == Self.tooLong ? "That was too long. Try a shorter one." : "The gateway could not transcribe that."
        }
    }

    /// The reason `WatchSpeechWire` gives for a take the gateway refuses for its size.
    static let tooLong = "it’s too long for your gateway."
}
