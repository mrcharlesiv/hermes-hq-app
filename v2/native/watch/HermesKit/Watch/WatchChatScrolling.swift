import Foundation

/// Settings › Chat scrolling: which transcript a chat opens with. Read when a chat opens; an open chat keeps the one it
/// opened with. Kept on the watch only.
nonisolated enum WatchChatScrolling: String, Codable, CaseIterable, Sendable {
    /// The full transcript, with everything the light one leaves out.
    case standard
    /// The light one (the default): see `WatchTranscriptFeatures.light`.
    case light

    var title: String { self == .standard ? "Standard" : "Light" }
    static let settingTitle = "Chat scrolling"
    /// Its own flat key: an unreadable settings block cannot lose it.
    static let defaultsKey = "watch.chatScrolling"

    static func load(_ defaults: UserDefaults) -> WatchChatScrolling {
        defaults.string(forKey: defaultsKey).flatMap(WatchChatScrolling.init(rawValue:)) ?? .light
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
        if defaults === UserDefaults.standard { CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication) }
    }

    var features: WatchTranscriptFeatures { self == .standard ? .standard : .light }
}

/// How the next scrolls are made. The watch cannot tell a finger from the Digital Crown (both give the scroll view the
/// same phases), so the person says which on the recorder's screen.
nonisolated enum WatchScrollInput: String, Codable, CaseIterable, Sendable {
    case finger, crown

    var title: String { self == .finger ? "Finger" : "Crown" }
}

/// One scroll of a chat, measured on the watch: numbers and two labels. No text, names, ids or addresses.
nonisolated struct WatchScrollRecord: Codable, Equatable, Sendable {
    var mode: WatchChatScrolling
    var input: WatchScrollInput
    /// From the scroll view reporting the pan (`interacting`) to the first change of its offset, ms. Nil: none came.
    var start: Double?
    /// From the crown's focus leaving the transcript to the pan being reported, ms, when that happened in the half
    /// second before the pan: the only earlier sign of a touch the app gets. Nil: no such sign.
    var touchLead: Double?
    /// How long the main thread had been busy without a pause when the pan was reported, ms. Not the touch: the run
    /// loop may have slept between the finger landing and this.
    var busyBefore: Double = 0
    /// The main thread's longest wait in the first 300 ms, and its waits longer than a frame added up, ms.
    var blockedMax: Double = 0
    var blockedSum: Double = 0
    /// How often the chat's view was built again in the first 300 ms.
    var bodies = 0
    /// Rows mounted.
    var rows = 0
    /// Changes of the content's height while the scroll ran and in the seconds after it.
    var heightChanges = 0
    /// The largest move of the scroll indicator that the person's scrolling does not explain, in percent of its travel:
    /// a resize or unusually large offset step while scrolling, and any move once it rested.
    var jumpDuring: Double = 0
    var jumpAfter: Double = 0
    /// The transcript lost the crown's focus with the chat in front, just before the pan or during the scroll.
    var focusLost = 0
    /// New scroll views made for the crown during the scroll and after it.
    var renewals = 0
}

/// Builds one scroll's record from what the chat reports. Times are seconds on any steady clock.
nonisolated struct WatchScrollTally: Equatable, Sendable {
    /// "The first 300 ms".
    static let window = 0.3
    /// How long after the scroll rests its indicator is still watched.
    static let after = 2.5
    /// A frame, ms: a wait of the main thread longer than this is counted.
    static let frame = 17.0

    private(set) var record: WatchScrollRecord
    let began: Double
    private(set) var rested: Double?
    private var last: Spot?

    private struct Spot: Equatable, Sendable {
        var offset: Double
        var progress: Double
        var height: Double
        var time: Double
    }

    /// `offset`, `progress`, `height`: where the scroll view was just before, if it has said.
    init(mode: WatchChatScrolling, input: WatchScrollInput, rows: Int, at time: Double, busyBefore: Double = 0,
         focusLostBefore: Bool = false, touchLead: Double? = nil, offset: Double? = nil, progress: Double = 0, height: Double = 0) {
        record = WatchScrollRecord(mode: mode, input: input, touchLead: touchLead, busyBefore: busyBefore, rows: rows,
                                   focusLost: focusLostBefore ? 1 : 0)
        began = time
        if let offset { last = Spot(offset: offset, progress: progress, height: height, time: time) }
    }

    /// Still collecting at `time`: until `after` seconds past the rest.
    func isOpen(at time: Double) -> Bool {
        guard let rested else { return true }
        return time - rested <= Self.after
    }

    /// The chat's view was built again.
    mutating func bodyEvaluated(at time: Double) {
        if time - began <= Self.window { record.bodies += 1 }
    }

    /// The main thread answered a ping posted at `time` after `ms`.
    mutating func blocked(_ ms: Double, postedAt time: Double, every interval: Double) {
        guard time - began <= Self.window else { return }
        record.blockedMax = max(record.blockedMax, ms)
        if ms > Self.frame { record.blockedSum += interval * 1000 }
    }

    /// The scroll view reported where it is: its `offset`, `progress` 0 at the top and 1 at the end, `height` of its
    /// content.
    mutating func sample(offset: Double, progress: Double, height: Double, at time: Double) {
        defer { last = Spot(offset: offset, progress: progress, height: height, time: time) }
        guard let last else { return }
        let moved = abs(progress - last.progress) * 100
        let grew = height != last.height
        if grew { record.heightChanges += 1 }
        if rested == nil {
            if record.start == nil, offset != last.offset { record.start = (time - began) * 1000 }
            // Flag suspect steps, not ordinary reversals. Allow 160 pt even for callbacks
            // delivered together, and more for a missed frame or a delayed sample.
            let oversized = abs(offset - last.offset) > max(160, (time - last.time) * 9_000)
            if grew || oversized { record.jumpDuring = max(record.jumpDuring, moved) }
        } else {
            record.jumpAfter = max(record.jumpAfter, moved)
        }
    }

    /// The scroll view came to rest.
    mutating func rest(at time: Double) { if rested == nil { rested = time } }

    mutating func focusLost() { record.focusLost += 1 }
    mutating func renewed() { record.renewals += 1 }
}

/// The last scrolls, newest last: in memory and in one small file on the watch.
nonisolated struct WatchScrollLog: Codable, Equatable, Sendable {
    static let limit = 20
    private(set) var records: [WatchScrollRecord] = []
    /// What the person said the next scrolls are made with.
    var input = WatchScrollInput.finger
    /// The guided test: how many scrolls it has recorded. Nil: none runs. The first `each` are the finger's, the next
    /// `each` the crown's: the recorder names them itself and the person only follows the tap on the wrist.
    private(set) var test: Int?
    /// The scrolls of the last test, finished or stopped.
    private(set) var tested: [WatchScrollRecord] = []
    static let each = 5

    /// Where the guided test is.
    enum Step: Equatable, Sendable {
        case off
        case finger(Int)
        case crown(Int)
        case done
    }

    var step: Step {
        guard let test else { return tested.isEmpty ? .off : .done }
        return test < Self.each ? .finger(test) : .crown(test - Self.each)
    }

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        records = Array(((try? values.decodeIfPresent([WatchScrollRecord].self, forKey: .records)) ?? []).suffix(Self.limit))
        input = (try? values.decodeIfPresent(WatchScrollInput.self, forKey: .input)) ?? .finger
        test = try? values.decodeIfPresent(Int.self, forKey: .test)
        tested = Array(((try? values.decodeIfPresent([WatchScrollRecord].self, forKey: .tested)) ?? []).prefix(2 * Self.each))
    }

    /// Keeps a scroll. While the test runs it is the test's too; the step the test moved to with it, if it did.
    @discardableResult
    mutating func add(_ record: WatchScrollRecord) -> Step? {
        records.append(record)
        if records.count > Self.limit { records.removeFirst(records.count - Self.limit) }
        guard let count = test else { return nil }
        tested.append(record)
        test = count + 1
        if count + 1 == Self.each { input = .crown; return .crown(0) }
        if count + 1 >= 2 * Self.each { test = nil; input = .finger; return .done }
        return nil
    }

    /// Start: the next `each` scrolls are the finger's, the `each` after them the crown's.
    mutating func startTest() {
        test = 0
        tested = []
        input = .finger
    }

    /// Stop: what the test has so far is its result.
    mutating func stopTest() {
        guard test != nil else { return }
        test = nil
        input = .finger
    }

    /// The test's result, seven lines that fit one 40 mm screen and one photograph: the finger's number, then the
    /// crown's. Medians; the jump is the largest. "new": new scroll views. "Touch seen": `touchLead`.
    var result: [String] {
        guard let first = tested.first else { return [] }
        let finger = tested.filter { $0.input == .finger }, crown = tested.filter { $0.input == .crown }
        func whole(_ values: [Double]) -> String { values.isEmpty ? "–" : String(Int(Self.median(values).rounded())) }
        func pair(_ value: (WatchScrollRecord) -> Double?) -> String {
            "\(whole(finger.compactMap(value))) · \(whole(crown.compactMap(value)))"
        }
        func jump(_ kept: [WatchScrollRecord]) -> String {
            kept.map { max($0.jumpDuring, $0.jumpAfter) }.max().map { String(format: "%.1f", $0) } ?? "–"
        }
        let leads = finger.compactMap(\.touchLead)
        return [
            "\(first.mode.title) · \(first.rows) rows · \(finger.count) + \(crown.count)",
            "Start \(pair { $0.start }) ms",
            "Busy before \(pair { $0.busyBefore }) ms",
            "Blocked \(pair { $0.blockedMax }) ms",
            "Jump \(jump(finger)) · \(jump(crown)) %",
            "Crown lost \(tested.reduce(0) { $0 + $1.focusLost }) · new \(tested.reduce(0) { $0 + $1.renewals })",
            leads.isEmpty ? "Touch not seen" : "Touch seen \(leads.count)/\(finger.count): \(whole(leads)) ms",
        ]
    }

    mutating func clear() { records = []; tested = []; test = nil; input = .finger }

    static func load(from url: URL) -> WatchScrollLog {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(WatchScrollLog.self, from: $0) } ?? WatchScrollLog()
    }

    func save(to url: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// A short plain list for one mode and input: the last scroll and the median of all kept. Nil with none.
    func summary(mode: WatchChatScrolling, input: WatchScrollInput) -> WatchScrollSummary? {
        let kept = records.filter { $0.mode == mode && $0.input == input }
        guard let last = kept.last else { return nil }
        func whole(_ value: Double) -> String { String(Int(value.rounded())) }
        func tenth(_ value: Double) -> String { String(format: "%.1f", value) }
        func both(_ value: (WatchScrollRecord) -> Double, _ text: (Double) -> String = whole) -> String {
            "\(text(value(last))) (\(text(Self.median(kept.map(value)))))"
        }
        let starts = kept.compactMap(\.start)
        let start = last.start.map(whole) ?? "none"
        return WatchScrollSummary(
            title: "\(mode.title) · \(input.title) · \(kept.count)",
            lines: [
                "Pan to first move: \(start) (\(starts.isEmpty ? "none" : whole(Self.median(starts)))) ms",
                "Busy before pan: \(both { $0.busyBefore }) ms",
                "Blocked, longest: \(both { $0.blockedMax }) ms",
                "Blocked, total: \(both { $0.blockedSum }) ms",
                "Chat rebuilt: \(both { Double($0.bodies) }) times",
                "Rows: \(both { Double($0.rows) })",
                "Height changes: \(both { Double($0.heightChanges) })",
                "Indicator jump: \(both({ $0.jumpDuring }, tenth)) %",
                "Jump after rest: \(both({ $0.jumpAfter }, tenth)) %",
                "Crown lost at touch: \(both { Double($0.focusLost) })",
                "New scroll views: \(both { Double($0.renewals) })",
            ])
    }

    /// Every mode and input that has scrolls, Light first.
    var summaries: [WatchScrollSummary] {
        [WatchChatScrolling.light, .standard].flatMap { mode in
            WatchScrollInput.allCases.compactMap { summary(mode: mode, input: $0) }
        }
    }
}

/// One group of the recorder's list: "last (median)" on every line.
nonisolated struct WatchScrollSummary: Equatable, Sendable {
    var title: String
    var lines: [String]
}
