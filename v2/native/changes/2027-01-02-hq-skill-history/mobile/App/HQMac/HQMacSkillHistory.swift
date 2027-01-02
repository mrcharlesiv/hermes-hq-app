import SwiftUI

extension HQMacSkillsModel {
    func offersHistory(_ skill: HQMacSkill) -> Bool {
        skill.on && skill.problem == nil && mac.offers("hq.skills.history") && mac.offers("hq.skills.version")
    }
}

/// No files, grants or bodies in the list. The one comparison lives only in the open sheet.
nonisolated struct HQMacSkillHistory {
    struct Version: Identifiable {
        let id, actor: String
        let at: Double
        let size: Int
        let restored, canRestore: Bool

        init?(_ row: JSONValue) {
            guard let id = row["id"]?.nonEmptyString, let at = row["at"]?.double,
                  let size = row["size"]?.int, size > 0, let restored = row["restored"]?.bool else { return nil }
            self.id = id
            self.at = at
            self.size = size
            self.restored = restored
            actor = row["actor"]?.string ?? "unknown"
            canRestore = row["canRestore"]?.bool == true
        }
    }
    struct Words {
        let about, steps: String

        init?(_ row: JSONValue?, size: Int) {
            guard let about = row?["description"]?.string, let steps = row?["instructions"]?.string,
                  about.utf16.count + steps.utf16.count == size else { return nil }
            self.about = about
            self.steps = steps
        }
    }
    struct Preview {
        let version: Version
        let current, earlier: Words
        let line: Int?
        let add, remove: String
        var same: Bool {
            earlier.about.utf8.elementsEqual(current.about.utf8) && earlier.steps.utf8.elementsEqual(current.steps.utf8)
        }

        init?(_ reply: JSONValue, history: HQMacSkillHistory, version: Version) {
            guard reply["agentId"]?.string == history.bot, reply["name"]?.string == history.name,
                  reply["revision"]?.string == history.revision, reply["id"]?.string == version.id,
                  let current = Words(reply["current"], size: history.current.size),
                  let earlier = Words(reply["earlier"], size: version.size) else { return nil }
            self.version = version
            self.current = current
            self.earlier = earlier
            line = reply["change"]?["line"]?.int
            add = reply["change"]?["add"]?.string ?? ""
            remove = reply["change"]?["remove"]?.string ?? ""
        }
    }

    let bot, name, revision: String
    let current: Version
    let versions: [Version]
    let keep: Int
    let canChange, canClear: Bool

    init?(_ reply: JSONValue, bot: String, name: String) {
        guard reply["agentId"]?.string == bot, reply["name"]?.string == name,
              let revision = reply["revision"]?.nonEmptyString, let row = reply["current"], let current = Version(row),
              let keep = reply["keep"]?.int, keep > 0, let rows = reply["versions"]?.array, rows.count <= keep else { return nil }
        self.bot = bot
        self.name = name
        self.revision = revision
        self.current = current
        self.keep = keep
        canChange = reply["canChange"]?.bool == true
        canClear = reply["canClear"]?.bool == true
        versions = rows.compactMap(Version.init)
        if versions.count != rows.count || Set(versions.map(\.id) + [current.id]).count != rows.count + 1 { return nil }
    }
}

@MainActor @Observable
final class HQMacSkillHistoryModel {
    enum Change { case restore, undo, clear }

    let editor: HQMacSkillsModel
    let name: String
    private(set) var history: HQMacSkillHistory?
    private(set) var preview: HQMacSkillHistory.Preview?
    private(set) var busy = false
    private(set) var problem: String?
    private(set) var status: String?
    private(set) var undo: String?

    init(editor: HQMacSkillsModel, name: String) { self.editor = editor; self.name = name }

    private var mac: HQMacBots { editor.mac }
    private var available: Bool {
        guard let skill = editor.skills.first(where: { $0.name == name }) else { return false }
        return editor.offersHistory(skill) && !editor.changing.contains(name)
    }
    private var writable: Bool { available && !editor.locked && history?.canChange == true && problem == nil }
    var canRestore: Bool { writable && mac.changes("hq.skills.restore") }
    var canClear: Bool {
        writable && mac.changes("hq.skills.clearHistory") && history?.canClear == true && history?.versions.isEmpty == false
    }
    private var target: [String: JSONValue] { ["agentId": .string(editor.botId), "name": .string(name)] }
    private func read(_ reply: JSONValue) throws -> HQMacSkillHistory {
        guard let result = HQMacSkillHistory(reply, bot: editor.botId, name: name) else { throw mac.unread }
        return result
    }

    func back() { if !busy { preview = nil } }

    func load() async {
        guard !busy else { return }
        guard available else { failed(mac.unread); return }
        busy = true
        defer { busy = false }
        preview = nil
        undo = nil
        status = nil
        problem = nil
        do {
            let reply = try await mac.ask("hq.skills.history", target)
            history = try read(reply)
        } catch { failed(error) }
    }

    func compare(_ id: String) async {
        guard available, !busy, let history, let version = history.versions.first(where: { $0.id == id }) else { return }
        busy = true
        defer { busy = false }
        var params = target
        params["revision"] = .string(history.revision)
        params["id"] = .string(id)
        do {
            let reply = try await mac.ask("hq.skills.version", params)
            guard let result = HQMacSkillHistory.Preview(reply, history: history, version: version) else { throw mac.unread }
            preview = result
        } catch { failed(error) }
    }

    func change(_ change: Change) async {
        guard !busy, let history else { return }
        var params = target
        params["revision"] = .string(history.revision)
        params["confirm"] = true
        switch change {
        case .clear:
            guard canClear else { return }
        case .restore:
            guard canRestore, let preview, preview.version.canRestore, !preview.same else { return }
            params["id"] = .string(preview.version.id)
        case .undo:
            guard canRestore, let undo, history.versions.first?.id == undo, history.versions.first?.canRestore == true else { return }
            params["id"] = .string(undo)
        }
        busy = true
        defer { busy = false }
        do {
            let reply = try await mac.ask(change == .clear ? "hq.skills.clearHistory" : "hq.skills.restore", params)
            let result = try read(reply)
            if change == .clear {
                guard result.versions.isEmpty, result.current.id == history.current.id else { throw mac.unread }
            } else {
                guard result.current.id != history.current.id, result.versions.first?.id == history.current.id else { throw mac.unread }
                await editor.load(quiet: true)
            }
            self.history = result
            preview = nil
            undo = change == .restore ? history.current.id : nil
            status = hqText(change == .clear ? "History cleared." : change == .undo ? "Restore undone." : "Skill restored.")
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

struct HQMacSkillHistoryRow: View {
    let editor: HQMacSkillsModel
    let name: String
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack {
                Label(hqText("Version history"), systemImage: "clock.arrow.circlepath").foregroundStyle(Color.hqLabel)
                Spacer()
                SettingsChevron()
            }.contentShape(Rectangle())
        }
        .accessibilityLabel(hqText("Version history") + " · " + name)
        .disabled(editor.changing.contains(name))
        .accessibilityIdentifier("hq-skill.history." + name)
        .sheet(isPresented: $open) {
            HQScaledRoot(HQMacSkillHistoryView(model: HQMacSkillHistoryModel(editor: editor, name: name)))
        }
    }
}

private struct HQMacSkillHistoryView: View {
    @State var model: HQMacSkillHistoryModel
    @Environment(\.dismiss) private var dismiss
    @State private var changes = 0
    @State private var clear = false
    @State private var restore = false

    var body: some View {
        let _ = changes
        NavigationStack {
            List {
                if let problem = model.problem {
                    Text(problem).foregroundStyle(Color.hqRed)
                    Button(hqText("Refresh versions")) { Task { await model.load() } }
                } else if let history = model.history {
                    if !model.canClear && !model.canRestore { Text(hqText("Read only")) }
                    if let preview = model.preview { comparison(preview) }
                    else { versions(history) }
                } else { ProgressView() }
            }
            .id(model.preview?.version.id ?? model.history?.revision)
            .hqGroupedPage()
            .navigationTitle(hqText(model.preview == nil ? "Version history" : "Compare skill versions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.busy { ProgressView() }
                    else if model.preview != nil { Button(hqText("Back")) { model.back() } }
                    else { Button(hqText("Refresh versions"), systemImage: "arrow.clockwise") { Task { await model.load() } } }
                }
                ToolbarItem(placement: .confirmationAction) { Button(hqText("Done")) { dismiss() } }
            }
            .disabled(model.busy)
        }
        .interactiveDismissDisabled(model.busy)
        .task { await model.load() }
        .task { for await chat in model.editor.mac.client.desk.changes() where chat.isEmpty { changes += 1 } }
        .alert(hqText("Clear skill history?"), isPresented: $clear) {
            Button(hqText("Cancel"), role: .cancel) {}
            Button(hqText("Clear history"), role: .destructive) { Task { await model.change(.clear) } }
        } message: { Text(HQMacWords.fill("Delete all earlier versions of %@? The current skill stays. This can’t be undone.", model.name)) }
        .alert(hqText("Restore this skill?"), isPresented: $restore) {
            Button(hqText("Cancel"), role: .cancel) {}
            Button(hqText("Restore version")) { Task { await model.change(.restore) } }
        } message: {
            Text(HQMacWords.fill("Replace the description and instructions for everyone using %@? Access, scripts and other files stay as they are.", model.name))
        }
    }

    @ViewBuilder private func versions(_ history: HQMacSkillHistory) -> some View {
        if let status = model.status {
            Section {
                Text(status).accessibilityIdentifier("hq-skill.status")
                if model.undo != nil && model.canRestore {
                    Button(hqText("Undo")) { Task { await model.change(.undo) } }.accessibilityIdentifier("hq-skill.undo")
                }
            }
        }
        Section(hqText("Current version") + " · " + model.name) { summary(history.current) }
        Section {
            if history.versions.isEmpty { Text(hqText("No earlier versions")) }
            ForEach(history.versions) { version in
                Button { Task { await model.compare(version.id) } } label: {
                    HStack { summary(version); Spacer(); SettingsChevron() }.contentShape(Rectangle())
                }.accessibilityIdentifier("hq-skill.preview")
            }
        } header: { Text(hqText("Earlier versions")) } footer: { HQSectionFooter {
            VStack(alignment: .leading, spacing: dp(6)) {
                Text(HQMacWords.fill("HQ keeps up to %@ earlier versions on the computer that runs this Bot. The Bot reads only the current version. Backups omit history.", history.keep.formatted()))
                if !history.canClear { Text(hqText("Open Skills on your Mac to see or clear versions private to other Bots.")) }
            }
        } }
        if model.canClear {
            Section { Button(hqText("Clear history"), role: .destructive) { clear = true }.accessibilityIdentifier("hq-skill.clear") }
        }
    }

    private func summary(_ version: HQMacSkillHistory.Version) -> some View {
        let actors = ["desktop": "Saved on desktop", "phone": "Saved on a paired device", "bot": "Saved by Bot",
                      "learned": "Skill learning", "import": "Imported skill"]
        let date = Date(timeIntervalSince1970: version.at / 1000)
        let count = version.size.formatted() + " " + hqText("characters")
        let actor = hqText(actors[version.actor] ?? "Unknown source")
        return VStack(alignment: .leading, spacing: dp(4)) {
            Text(version.at == 0 ? hqText("Starting version") : date.formatted(date: .abbreviated, time: .standard))
                .foregroundStyle(Color.hqLabel)
            Text((version.restored ? hqText("Restored") + " · " : "") + actor + " · " + count)
                .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
        }
    }

    @ViewBuilder private func comparison(_ preview: HQMacSkillHistory.Preview) -> some View {
        Section(model.name) { summary(preview.version) }
        if preview.same { Text(hqText("These versions match.")) }
        if !preview.version.canRestore {
            Text(hqText("Some Bots using this skill didn’t have access to that version. You can compare it here."))
        }
        if let line = preview.line {
            Text(HQMacWords.fill("Instructions differ from line %@.", line.formatted()))
            if !preview.add.isEmpty { words("Would add", preview.add) }
            if !preview.remove.isEmpty { words("Would remove", preview.remove) }
        }
        words("Earlier description", preview.earlier.about)
        words("Current description", preview.current.about)
        words("Earlier instructions", preview.earlier.steps)
        words("Current instructions", preview.current.steps)
        if !preview.same && preview.version.canRestore && model.canRestore {
            Section { Button(hqText("Restore version…")) { restore = true }.accessibilityIdentifier("hq-skill.restore") }
        }
    }

    private func words(_ label: String, _ text: String) -> some View {
        Section(hqText(label)) {
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
