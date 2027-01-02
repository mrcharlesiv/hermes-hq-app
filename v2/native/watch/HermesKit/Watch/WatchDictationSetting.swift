import Foundation

/// Who turns speech into words on the watch (the watch's Settings › Dictation).
nonisolated enum WatchDictationSource: String, Codable, CaseIterable, Sendable {
    /// The watch records; the gateway's Speech to Text transcribes (`POST /api/audio/transcribe`).
    case hermes
    /// The system's own dictation in the watch's text input. watchOS has no Speech framework, so the watch can't hear
    /// words itself the way the iPhone does.
    case device

    var title: String { self == .hermes ? "Hermes" : "Apple Watch" }

    /// The iPhone's choice, made the way its dictation picks who hears the words (`DictationController.canListenLocally`,
    /// Settings › Voice: Live Words and Words From): this device only with Live Words on and Words From set to this
    /// device; otherwise Hermes transcribes (Words From Hermes, or Live Words off: the recording goes to Hermes).
    static func phone(liveWordsOn: Bool, wordsFromDevice: Bool) -> WatchDictationSource {
        liveWordsOn && wordsFromDevice ? .device : .hermes
    }
}

/// The dictation the watch uses. The iPhone's setting until the person picks one on the watch; after that the newest
/// change wins: the watch's pick stays until the iPhone's setting changes again (the same value sent again with every
/// handoff is not a change). Kept in the watch's defaults; nothing secret.
nonisolated struct WatchDictationChoice: Codable, Equatable, Sendable {
    nonisolated enum Winner: String, Codable, Sendable { case phone, watch }

    private(set) var phone: WatchDictationSource?
    private(set) var watch: WatchDictationSource?
    private(set) var winner: Winner = .phone

    /// Apple Watch when nothing was said: the iPhone's own default (Live Words on, words from this device).
    var effective: WatchDictationSource {
        switch winner {
        case .watch: watch ?? phone ?? .device
        case .phone: phone ?? .device
        }
    }

    /// The iPhone's setting as the last handoff carried it.
    mutating func phoneSent(_ value: WatchDictationSource?) {
        guard let value, value != phone else { return }
        let first = phone == nil
        phone = value
        // The iPhone's first word doesn't undo a pick made on the watch before any handoff carried one.
        if first && winner == .watch { return }
        winner = .phone
    }

    /// Picked in the watch's Settings.
    mutating func choose(_ value: WatchDictationSource) {
        watch = value
        winner = .watch
    }

    static let defaultsKey = "watch.dictation.choice"

    static func load(_ defaults: UserDefaults) -> WatchDictationChoice {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(WatchDictationChoice.self, from: $0) } ?? WatchDictationChoice()
    }

    func save(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    /// Under the setting: where the value came from.
    var origin: String {
        winner == .watch ? "Set on this watch. Changing it on your iPhone changes it here too."
                         : "From your iPhone: Settings › Voice › Words From."
    }
}
