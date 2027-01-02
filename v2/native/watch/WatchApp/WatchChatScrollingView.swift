import SwiftUI

/// Settings › Chat scrolling: a scroll test anyone can run (Start, five scrolls with a finger, five turns of the
/// Crown, one short result), and which transcript a chat opens with.
struct WatchChatScrollingView: View {
    let store: WatchStore
    @State private var log = WatchScrollLog()

    static let steps = "Open a chat. Scroll \(WatchScrollLog.each) times with a finger. After the tap on your wrist, turn the Crown \(WatchScrollLog.each) times, pausing between turns. Come back here."

    var body: some View {
        List {
            if log.step == .done {
                Section("Result: finger · Crown") {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(log.result, id: \.self) { Text($0).lineLimit(1).minimumScaleFactor(0.7) }
                    }
                    .font(.system(size: 12)).monospacedDigit()
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("watch.scrolling.result")
                }
            }
            Section {
                switch log.step {
                case .off, .done:
                    Button(log.step == .done ? "Start again" : "Start test") {
                        WatchScrollRecorder.shared.startTest()
                        log = WatchScrollRecorder.shared.log
                    }
                    .accessibilityIdentifier("watch.scrolling.start")
                case .finger(let count):
                    progress("Finger: \(count) of \(WatchScrollLog.each)")
                case .crown(let count):
                    progress("Crown: \(count) of \(WatchScrollLog.each)")
                }
            } footer: {
                Text(Self.steps).accessibilityIdentifier("watch.scrolling.steps")
            }
            Section {
                Picker("Transcript", selection: Binding(get: { store.chatScrolling }, set: { store.setChatScrolling($0) })) {
                    ForEach([WatchChatScrolling.light, .standard], id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("watch.scrolling.mode")
            } footer: {
                Text("Applies when a chat opens.")
            }
            Section {
                NavigationLink("All scrolls") { WatchScrollDetailsView() }
                    .accessibilityIdentifier("watch.scrolling.details")
            } footer: {
                Text("Numbers only, kept on this watch. The clock starts when the system reports the scroll: the moment the finger lands cannot be timed.")
                    .accessibilityIdentifier("watch.scrolling.note")
            }
        }
        .navigationTitle(WatchChatScrolling.settingTitle)
        .onAppear { log = WatchScrollRecorder.shared.log }
    }

    @ViewBuilder private func progress(_ text: String) -> some View {
        Text(text).accessibilityIdentifier("watch.scrolling.progress")
        Button("Stop", role: .destructive) {
            WatchScrollRecorder.shared.stopTest()
            log = WatchScrollRecorder.shared.log
        }
        .accessibilityIdentifier("watch.scrolling.stop")
    }
}

/// Every kept scroll (the last twenty, in a test or not), by transcript and input: last and median.
struct WatchScrollDetailsView: View {
    @State private var log = WatchScrollLog()

    var body: some View {
        List {
            Section {
                Picker("Recording", selection: Binding(get: { log.input }, set: { input in
                    WatchScrollRecorder.shared.setInput(input)
                    log = WatchScrollRecorder.shared.log
                })) {
                    ForEach(WatchScrollInput.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("watch.scrolling.input")
            } footer: {
                Text("Outside a test, say what you scroll with next: the watch cannot tell a finger from the Crown.")
            }
            if log.summaries.isEmpty {
                Section {
                    Text("No scrolls yet. Open a chat and scroll.")
                        .font(.caption2).foregroundStyle(.secondary)
                        .accessibilityIdentifier("watch.scrolling.empty")
                }
            }
            ForEach(log.summaries, id: \.title) { summary in
                Section(summary.title) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(summary.lines, id: \.self) { Text($0) }
                    }
                    .font(.system(size: 11)).monospacedDigit()
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("watch.scrolling.summary")
                }
            }
            Section {
                if !log.records.isEmpty {
                    Button("Clear", role: .destructive) {
                        WatchScrollRecorder.shared.clear()
                        log = WatchScrollRecorder.shared.log
                    }
                    .accessibilityIdentifier("watch.scrolling.clear")
                }
            } footer: {
                Text("Last scroll (median of the last \(WatchScrollLog.limit) kept).")
            }
        }
        .navigationTitle("All scrolls")
        .onAppear { log = WatchScrollRecorder.shared.log }
    }
}
