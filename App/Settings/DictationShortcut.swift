// A device-local shortcut, never part of the gateway config or synced UI preferences.
import UIKit

struct DictationShortcut: Equatable {
    let input: String
    let modifiers: UIKeyModifierFlags
    static let allowed: UIKeyModifierFlags = [.control, .alternate, .shift, .command]
    static let defaultValue = DictationShortcut(input: "d", modifiers: [.shift, .command])!

    init?(input: String, modifiers: UIKeyModifierFlags) {
        let flags = modifiers.intersection(Self.allowed)
        guard !flags.intersection([.command, .control, .alternate]).isEmpty,
              input.count == 1, let scalar = input.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar), !input.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        self.input = input.lowercased()
        self.modifiers = flags
    }

    var display: String { KeyCommands.keyName(input, modifiers) }
    var stored: String { "\(modifiers.rawValue):\(input)" }

    init?(stored: String) {
        let parts = stored.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let raw = Int(parts[0]) else { return nil }
        self.init(input: String(parts[1]), modifiers: UIKeyModifierFlags(rawValue: raw))
    }

    func command() -> UIKeyCommand {
        let command = UIKeyCommand(title: String(localized: "Dictate with Hermes"), action: ChatMenuBar.dictate, input: input, modifierFlags: modifiers)
        command.discoverabilityTitle = command.title
        command.repeatBehavior = .nonRepeatable
        return command
    }

    /// Use the same command table as the menu and shortcuts sheet; include responder-chain aliases too.
    var conflict: String? {
        let commands = KeyCommands.tableCommands().map(\.command) + KeyCommands.alternates
        if let match = commands.first(where: {
            $0.action != ChatMenuBar.dictate && $0.input?.lowercased() == input
                && $0.modifierFlags.intersection(Self.allowed) == modifiers
        }) { return match.title.isEmpty ? String(localized: "another app action") : match.title }
        // UIKit supplies these outside the app's own table. Don't steal text editing or system window keys.
        let standard: [(String, UIKeyModifierFlags, String)] = [
            ("a", .command, String(localized: "Select All")), ("c", .command, String(localized: "Copy")), ("v", .command, String(localized: "Paste")),
            ("x", .command, String(localized: "Cut")), ("z", .command, String(localized: "Undo")), ("z", [.shift, .command], String(localized: "Redo")),
            ("v", [.alternate, .shift, .command], String(localized: "Paste and Match Style")),
            ("h", .command, String(localized: "Hide")), ("h", [.alternate, .command], String(localized: "Hide Others")),
            ("q", .command, String(localized: "Quit")), ("m", .command, String(localized: "Minimize")),
            ("m", [.alternate, .command], String(localized: "Minimize All")), ("/", [.shift, .command], String(localized: "Help"))
        ]
        return standard.first { $0.0 == input && $0.1 == modifiers }?.2
    }
}

enum DictationShortcutPref {
    static let key = "hqn.dictationShortcut"
    static let didChange = Notification.Name("hqn.dictationShortcut.changed")

    static func read(from defaults: UserDefaults = .standard) -> DictationShortcut? {
        guard let value = defaults.string(forKey: key) else { return .defaultValue }
        if value.isEmpty { return nil }
        return DictationShortcut(stored: value) ?? .defaultValue
    }

    static func write(_ value: DictationShortcut?, to defaults: UserDefaults = .standard) {
        defaults.set(value?.stored ?? "", forKey: key)
        KeyCommands.clearKeyCache()
        UIMenuSystem.main.setNeedsRebuild()
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func command(for value: DictationShortcut?) -> UIKeyCommand? { value?.command() }
}
