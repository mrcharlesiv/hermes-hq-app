// The HQ Bot's own setting, in the approval slot of the iPhone sheet and the iPad model card.
import UIKit

@MainActor
final class HQModelApproval {
    let row = PanelRow(symbol: "checkmark.shield.fill", name: hqText("Auto-approve all requests"), end: .toggle, noteLines: 4)
    private let mac: HQMacBots
    private let profile: String
    private let unlock: HQMacUnlock
    private let current: () -> Bool
    private let confirm: (String, String, @escaping () -> Void) -> Void
    private var editor: HQMacBotEditorModel?
    private var watching: Task<Void, Never>?
    private var offline = false
    private var busy = false
    private(set) var error: String?
    var changed: (() -> Void)?

    static func make(_ screen: ChatViewController) -> HQModelApproval? {
        guard let live = screen.session as? LiveChatSession, let mac = HQMacBots(live.client) else { return nil }
        let profile = live.profile
        return HQModelApproval(mac: mac, profile: profile, current: { [weak screen, weak live] in
            guard let screen, let live, (screen.session as? LiveChatSession) === live else { return false }
            return live.profile == profile && live.connection == .ready
                && (live.client as? OpenClawGatewayClient) === mac.client
        }, confirm: { [weak screen] title, warning, proceed in
            guard let screen else { return }
            TextPrompt.confirm(title: title, message: warning, action: hqText("Turn On"), from: screen, done: proceed)
        })
    }

    init?(mac: HQMacBots, profile: String, unlock: HQMacUnlock = .shared, current: @escaping () -> Bool,
          confirm: @escaping (String, String, @escaping () -> Void) -> Void) {
        guard !profile.isEmpty, mac.offers("hq.bot.approvals"), mac.offers("hq.bot.get") else { return nil }
        self.mac = mac
        self.profile = profile
        self.unlock = unlock
        self.current = current
        self.confirm = confirm
        row.accessibilityIdentifier = "model.panel.hq.auto-approve"
        row.addAction(UIAction { [weak self] _ in self?.tapped() }, for: .touchUpInside)
        let updates = mac.client.desk.changes()
        watching = Task { [weak self] in
            for await key in updates where key.isEmpty { self?.sync() }
        }
    }

    deinit { watching?.cancel() }

    func display(offline: Bool) {
        self.offline = offline
        if !offline && editor == nil && !busy && error == nil { read() }
        render()
    }

    private func sync() {
        guard !busy else { return }
        if let bot = editor?.loaded,
           mac.client.desk.revision(of: profile) != bot.revision || mac.isBarred(profile) != bot.barred {
            read()
        }
        render()
        changed?()
    }

    private func read() {
        guard !busy, !offline, current() else { return }
        busy = true
        Task { [weak self] in await self?.reload() }
    }

    private func reload(after problem: String? = nil) async {
        // A fresh read never carries the previous editor's unconfirmed changes to another revision.
        let next = HQMacBotEditorModel(mac: mac, botId: profile, unlock: unlock)
        await next.load(approvalOnly: true)
        if case .failed(let reason) = next.state {
            error = reason
            editor = nil
        } else {
            editor = next
            error = problem
        }
        busy = false
        render()
        changed?()
    }

    private var writable: Bool {
        !offline && current() && mac.canEdit(profile) && editor?.canChangeAutoApproval == true
    }

    private func render() {
        let bot = editor?.loaded
        let on = bot?.autoApprove == true
        row.lit = on
        row.showsToggle = bot != nil
        row.setSymbol(on ? "shield.slash.fill" : "checkmark.shield.fill", warning: on)
        if let bot {
            row.value = hqText(on ? "On" : "Off")
            let scope = HQMacWords.fill("All chats and jobs for %@", bot.name)
            if bot.barred || mac.isBarred(profile) {
                row.note = hqText("Allow Full access in Settings → Phones on your Mac.")
            } else if !mac.canEdit(profile) || !mac.changes("hq.bot.approvals") {
                row.note = hqText("Read only")
            } else {
                row.note = on ? scope + " · " + hqText("Turning this off keeps Full access.") : scope
            }
        } else {
            row.value = hqText(error == nil ? "Loading…" : "Try again")
            row.note = nil
        }
        row.isEnabled = !busy && (bot == nil ? error != nil && !offline && current() : writable)
    }

    private func tapped() {
        guard !busy, !offline, current() else { return }
        guard let editor, let bot = editor.loaded else { error = nil; read(); render(); changed?(); return }
        guard writable else { return }
        let hadFull = mac.hasFull
        let save = { [weak self, weak editor] in
            guard let self, let editor, self.editor === editor, !self.busy, self.writable else { return }
            // A new phone grant needs a warning that explicitly describes it.
            guard bot.autoApprove || !hadFull || self.mac.hasFull else { self.read(); self.render(); return }
            self.busy = true
            self.error = nil
            self.render()
            self.changed?()
            Task { await self.save(editor, on: !bot.autoApprove, hadFull: hadFull) }
        }
        if bot.autoApprove { save() }
        else { confirm(HQMacWords.fill("Auto-approve all requests for %@?", bot.name), editor.approvalWarning, save) }
    }

    private func save(_ editor: HQMacBotEditorModel, on: Bool, hadFull: Bool) async {
        guard writable else { busy = false; render(); return }
        editor.setAutoApproval(on)
        // Use Edit Bot's revision check, Full access confirmation and fresh device proof.
        _ = await editor.save(stillCurrent: { [weak self] in
            guard let self else { return false }
            return !self.offline && self.current() && self.mac.canEdit(self.profile)
                && (!on || !hadFull || self.mac.hasFull)
        })
        await reload(after: editor.problem)
    }
}
