import SwiftUI

extension HQMacTextModel {
    var historyBot: String? {
        guard case .notes(let bot) = kind, mac.offers("hq.notes.history"), mac.offers("hq.notes.version") else { return nil }
        return bot
    }
}

/// Kept only while the sheet is open. The list contains no previous note bodies.
nonisolated struct HQMacNoteHistory {
    struct Version: Identifiable {
        let id, actor: String
        let at: Double
        let size: Int
        let restored: Bool

        init?(_ row: JSONValue) {
            guard let id = row["id"]?.nonEmptyString, let at = row["at"]?.double,
                  let size = row["size"]?.int, size >= 0, let restored = row["restored"]?.bool else { return nil }
            self.id = id
            self.at = at
            self.size = size
            self.restored = restored
            actor = row["actor"]?.string ?? "unknown"
        }
    }
    struct Preview {
        let version: Version
        let text: String
        let added, removed: [String]

        init?(_ reply: JSONValue, bot: String, version: Version) {
            guard reply["agentId"]?.string == bot, reply["revision"]?.string == version.id,
                  let text = reply["text"]?.string, text.utf16.count == version.size,
                  let adds = reply["added"]?.array, let removes = reply["removed"]?.array else { return nil }
            self.version = version
            self.text = text
            added = adds.compactMap { $0.string }
            removed = removes.compactMap { $0.string }
            if added.count != adds.count || removed.count != removes.count { return nil }
        }
    }

    let current: HQMacText
    let head: Version
    let versions: [Version]
    let keep: Int

    init?(_ reply: JSONValue, bot: String) {
        guard reply["agentId"]?.string == bot, let row = reply["current"], let current = HQMacText(row),
              let head = Version(row), current.revision == head.id, current.text.utf16.count == head.size,
              let keep = reply["keep"]?.int, keep > 0, let rows = reply["versions"]?.array, rows.count <= keep else { return nil }
        self.current = current
        self.head = head
        self.keep = keep
        versions = rows.compactMap(Version.init)
        if versions.count != rows.count || Set(versions.map(\.id) + [head.id]).count != rows.count + 1 { return nil }
    }
}

@MainActor @Observable
final class HQMacNoteHistoryModel {
    enum Change { case restore, recover, undo, clear }

    let editor: HQMacTextModel
    let bot: String
    private(set) var history: HQMacNoteHistory?
    private(set) var preview: HQMacNoteHistory.Preview?
    private(set) var busy = false
    private(set) var problem: String?
    private(set) var status: String?
    private(set) var undo: String?

    init(editor: HQMacTextModel, bot: String) { self.editor = editor; self.bot = bot }

    var editing: Bool { editor.changed || editor.stale || editor.saving }
    private var mac: HQMacBots { editor.mac }
    private var writable: Bool {
        editor.historyBot == bot && editor.canSave && !editing && !mac.isBarred(bot) && problem == nil
    }
    var canRestore: Bool {
        guard writable, mac.changes("hq.notes.restore"), let history else { return false }
        return history.head.size <= history.current.limit
    }
    var canRecover: Bool { canRestore && mac.changes("hq.notes.recover") }
    var canClear: Bool { writable && mac.changes("hq.notes.clearHistory") && history?.versions.isEmpty == false }

    func back() { if !busy { preview = nil } }

    func load() async {
        guard editor.historyBot == bot, !busy else { return }
        busy = true
        defer { busy = false }
        preview = nil
        problem = nil
        undo = nil
        status = nil
        do {
            let reply = try await mac.ask("hq.notes.history", ["agentId": .string(bot)])
            guard let result = HQMacNoteHistory(reply, bot: bot) else { throw mac.unread }
            history = result
        } catch { failed(error) }
    }

    func compare(_ version: HQMacNoteHistory.Version) async {
        guard !busy, editor.historyBot == bot, let history, history.versions.contains(where: { $0.id == version.id }) else { return }
        busy = true
        defer { busy = false }
        do {
            let reply = try await mac.ask("hq.notes.version", ["agentId": .string(bot), "id": .string(version.id),
                                                               "revision": .string(history.head.id)])
            guard let result = HQMacNoteHistory.Preview(reply, bot: bot, version: version) else { throw mac.unread }
            preview = result
        } catch { failed(error) }
    }

    func change(_ change: Change, index: Int? = nil) async {
        guard !busy, let history else { return }
        var params: [String: JSONValue] = ["agentId": .string(bot), "revision": .string(history.head.id), "confirm": true]
        switch change {
        case .clear:
            guard canClear else { return }
        case .recover:
            guard canRecover, let preview, let index, preview.added.indices.contains(index) else { return }
            params["id"] = .string(preview.version.id)
            params["index"] = .number(Double(index))
        case .restore:
            guard canRestore, let preview, !preview.text.utf8.elementsEqual(history.current.text.utf8) else { return }
            params["id"] = .string(preview.version.id)
        case .undo:
            guard canRestore, let undo else { return }
            params["id"] = .string(undo)
        }
        busy = true
        defer { busy = false }
        do {
            let method = change == .clear ? "hq.notes.clearHistory" : change == .recover ? "hq.notes.recover" : "hq.notes.restore"
            let reply = try await mac.ask(method, params)
            guard let result = HQMacNoteHistory(reply, bot: bot) else { throw mac.unread }
            if change == .clear {
                guard result.versions.isEmpty, result.head.id == history.head.id else { throw mac.unread }
            } else {
                guard result.head.id != history.head.id, result.versions.first?.id == history.head.id else { throw mac.unread }
            }
            self.history = result
            preview = nil
            editor.reflectHistory(result.current, bot: bot)
            undo = change == .restore || change == .recover ? result.versions.first?.id : nil
            status = hqText(change == .clear ? "History cleared." : change == .undo ? "Restore undone." : change == .recover ? "Note restored." : "Notes restored.")
        } catch { failed(error) }
    }

    private func failed(_ error: any Error) {
        problem = HQMacWords.reason(error)
        history = nil
        preview = nil
        status = nil
        undo = nil
    }
}

struct HQMacNoteHistoryRow: View {
    let editor: HQMacTextModel
    let bot: String
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack {
                Label(hqText("Version history"), systemImage: "clock.arrow.circlepath").foregroundStyle(Color.hqLabel)
                Spacer()
                SettingsChevron()
            }.contentShape(Rectangle())
        }
        .disabled(editor.saving)
        .accessibilityIdentifier("hq-text.history")
        .sheet(isPresented: $open) {
            HQScaledRoot(HQMacNoteHistoryView(model: HQMacNoteHistoryModel(editor: editor, bot: bot)))
        }
    }
}

private struct HQMacNoteHistoryView: View {
    @State var model: HQMacNoteHistoryModel
    @Environment(\.dismiss) private var dismiss
    @State private var changes = 0
    @State private var clear = false
    @State private var restore = false
    @State private var selectedNote: Int?

    var body: some View {
        let _ = changes
        NavigationStack {
            List {
                if let problem = model.problem {
                    Text(problem).foregroundStyle(Color.hqRed)
                    Button(hqText("Refresh versions")) { Task { await model.load() } }
                } else if let history = model.history {
                    if model.editing { Text(hqText("Finish editing your note before changing history.")) }
                    else if !model.canClear && !model.canRestore { Text(hqText("Read only")) }
                    if let preview = model.preview { comparison(preview, history) }
                    else { versions(history) }
                } else { ProgressView() }
            }
            .id(model.preview?.version.id ?? model.history?.head.id)
            .hqGroupedPage()
            .navigationTitle(hqText(model.preview == nil ? "Version history" : "Compare notes"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.preview != nil { Button(hqText("Back")) { model.back() } }
                    else if model.busy { ProgressView() }
                    else { Button(hqText("Refresh versions"), systemImage: "arrow.clockwise") { Task { await model.load() } } }
                }
                ToolbarItem(placement: .confirmationAction) { Button(hqText("Done")) { dismiss() } }
            }
            .disabled(model.busy)
        }
        .interactiveDismissDisabled(model.busy)
        .task { await model.load() }
        .task { for await chat in model.editor.mac.client.desk.changes() where chat.isEmpty { changes += 1 } }
        .alert(hqText("Clear note history?"), isPresented: $clear) {
            Button(hqText("Cancel"), role: .cancel) {}
            Button(hqText("Clear history"), role: .destructive) { Task { await model.change(.clear) } }
        } message: { Text(HQMacWords.fill("All earlier versions for %@ will be deleted. Current notes stay. This can’t be undone.", model.bot)) }
        .alert(hqText("Restore this note?"), isPresented: Binding(
            get: { selectedNote != nil }, set: { if !$0 { selectedNote = nil } }
        ), presenting: selectedNote) { index in
            Button(hqText("Cancel"), role: .cancel) {}
            Button(hqText("Restore note")) { Task { await model.change(.recover, index: index) } }
        } message: { index in
            if let preview = model.preview, preview.added.indices.contains(index) {
                Text(verbatim: hqText("This adds one note and keeps all current notes.") + "\n\n" + preview.added[index])
            }
        }
        .alert(hqText("Restore these notes?"), isPresented: $restore) {
            Button(hqText("Cancel"), role: .cancel) {}
            Button(hqText("Restore version")) { Task { await model.change(.restore) } }
        } message: { Text(HQMacWords.fill("This replaces the notes %@ reads. The current notes will stay in history.", model.bot)) }
    }

    @ViewBuilder private func versions(_ history: HQMacNoteHistory) -> some View {
        if let status = model.status {
            Section {
                Text(status).accessibilityIdentifier("hq-versions.status")
                if model.undo != nil && model.canRestore {
                    Button(hqText("Undo")) { Task { await model.change(.undo) } }.accessibilityIdentifier("hq-versions.undo")
                }
            }
        }
        Section(hqText("Current notes") + " · " + model.bot) { summary(history.head) }
        Section {
            if history.versions.isEmpty { Text(hqText("No earlier versions")) }
            ForEach(history.versions) { version in
                Button { Task { await model.compare(version) } } label: {
                    HStack { summary(version); Spacer(); SettingsChevron() }.contentShape(Rectangle())
                }.accessibilityIdentifier("hq-versions.preview")
            }
        } header: { Text(hqText("Earlier versions")) } footer: { HQSectionFooter {
            Text(HQMacWords.fill("HQ keeps up to %@ earlier versions on the computer that runs this Bot. The Bot reads only the current version. Backups omit history.", history.keep.formatted()))
        } }
        if model.canClear {
            Section {
                Button(hqText("Clear history"), role: .destructive) { clear = true }.accessibilityIdentifier("hq-versions.clear")
            }
        }
    }

    private func summary(_ version: HQMacNoteHistory.Version) -> some View {
        let actors = ["desktop": "Saved on desktop", "phone": "Saved on a paired device", "bot": "Saved by Bot", "import": "Imported notes"]
        let date = Date(timeIntervalSince1970: version.at / 1000)
        let count = version.size == 0 ? hqText("Empty notes") : version.size.formatted() + " " + hqText("characters")
        let actor = hqText(actors[version.actor] ?? "Unknown source")
        return VStack(alignment: .leading, spacing: dp(4)) {
            Text(version.at == 0 ? hqText("Starting version") : date.formatted(date: .abbreviated, time: .standard))
                .foregroundStyle(Color.hqLabel)
            Text((version.restored ? hqText("Restored") + " · " : "") + actor + " · " + count)
                .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
        }
    }

    @ViewBuilder private func comparison(_ preview: HQMacNoteHistory.Preview, _ history: HQMacNoteHistory) -> some View {
        let same = preview.text.utf8.elementsEqual(history.current.text.utf8)
        Section { summary(preview.version) }
        if same { Text(hqText("These notes match the current version.")) }
        else if preview.added.isEmpty && preview.removed.isEmpty { Text(hqText("Only order or formatting changed.")) }
        if !preview.added.isEmpty {
            Section(hqText("Would add")) {
                ForEach(preview.added.indices, id: \.self) { index in
                    VStack(alignment: .leading) {
                        Text(verbatim: preview.added[index]).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if model.canRecover {
                            Button(hqText("Restore just this note…")) { selectedNote = index }
                                .buttonStyle(.borderless).accessibilityIdentifier("hq-versions.recover.\(index)")
                        }
                    }
                }
            }
        }
        if !preview.removed.isEmpty { words("Would remove", preview.removed.joined(separator: "\n")) }
        words("Earlier notes", preview.text)
        words("Current notes", history.current.text)
        if history.head.size > history.current.limit { Text(hqText("Shorten the current notes to the limit before restoring a version.")) }
        if !same && model.canRestore {
            Section {
                Button(hqText("Restore version…")) { restore = true }.accessibilityIdentifier("hq-versions.restore")
            }
        }
    }

    private func words(_ label: String, _ text: String) -> some View {
        Section(hqText(label)) {
            Text(verbatim: text.isEmpty ? hqText("Empty notes") : text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
