// [settings] The words of a finished background process's alert (docs/spec/3x-settings.md §15b; the web's
// `composer-status.ts`: first line of the command, " (exit N)" for any exit code, then the last lines of its output).
// The head is the job's name, not its raw first line: a leading `# comment` names it outright, and otherwise the
// setup a bot puts in front (`cd …`, `export …`, `FOO=bar`) gives way to the program it ran and the folder it ran in.

import Foundation

nonisolated enum BackgroundTaskText {
    static func failed(exitCode: Int?) -> Bool { (exitCode ?? 0) != 0 }

    static func line(command: String?, status: String?, exitCode: Int?, tail: String?) -> String {
        var head = title(command: command)
        if let exitCode { head += String(localized: " (exit \(exitCode))") }
        let lines = (tail ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(3)
        let title = failed(exitCode: exitCode) ? String(localized: "Background task failed") : String(localized: "Background task finished")
        return String(([title + ": " + head] + lines).joined(separator: "\n").prefix(240))
    }

    /// A readable name for a background command: "Archiving Mac build 42" for `# Archiving Mac build 42\n…`,
    /// "python3 scripts/ship.py archive · ship-42-mac" for `cd …/ship-42-mac && BUILD=42 python3 scripts/ship.py archive > log`.
    static func title(command: String?) -> String {
        if let comment = comment(command: command) { return comment }
        let (run, folder) = parts(command)
        if let run { return folder.map { "\(run) · \($0)" } ?? run }
        if let folder { return "cd \(folder)" }
        // Nothing but loop words and setup (`for i in …; do sleep 30; done`): its own first line says the most.
        return lines(command).first(where: { !$0.hasPrefix("#") }) ?? String(localized: "background process")
    }

    /// The bot's own name for the job: a `# comment` before its first command (not a `#!` line).
    static func comment(command: String?) -> String? {
        guard let first = lines(command).first, first.hasPrefix("#"), !first.hasPrefix("#!") else { return nil }
        let words = first.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : words
    }

    /// The first real program it runs ("python3 scripts/ship.py archive"), past setup steps.
    static func program(command: String?) -> String? { parts(command).run }

    /// The folder it moved into before that program (the last path component of its `cd`).
    static func folder(command: String?) -> String? { parts(command).folder }

    private static func lines(_ command: String?) -> [String] {
        (command ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func parts(_ command: String?) -> (run: String?, folder: String?) {
        var folder: String?
        for line in lines(command) where !line.hasPrefix("#") {
            for segment in segments(line) {
                if let dir = changedDirectory(segment) { folder = dir; continue }
                guard let run = program(segment) else { continue }
                return (run, folder)
            }
        }
        return (nil, folder)
    }

    /// What a quiet job's row says under its name: "Writing to archive.log" when its output goes to a file (so the
    /// row can't show it), else "No output yet".
    static func quietLine(command: String?) -> String {
        let words = (command ?? "").split(whereSeparator: { $0 == " " || $0.isNewline }).map(String.init)
        for (i, word) in words.enumerated() {
            var target: String?
            if word == ">" || word == ">>" || word == "&>" || word == "1>" { target = words.indices.contains(i + 1) ? words[i + 1] : nil }
            else if word.hasPrefix(">>") || word.hasPrefix("&>") || word.hasPrefix("1>") { target = String(word.dropFirst(2)) }
            else if word.hasPrefix(">"), !word.hasPrefix(">&") { target = String(word.dropFirst()) }
            guard let path = target?.trimmingCharacters(in: CharacterSet(charactersIn: "\"';&|)")), !path.isEmpty,
                  !path.hasPrefix("&"), path != "/dev/null" else { continue }
            let name = path.split(separator: "/").last.map(String.init) ?? path
            return String(localized: "Writing to \(name)")
        }
        return String(localized: "No output yet")
    }

    /// The command's steps, split on `&&`, `||` and `;`.
    private static func segments(_ line: String) -> [String] {
        var parts = [line]
        for separator in ["&&", "||", ";"] {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The folder a `cd`/`pushd` step moves into, as its last path component.
    private static func changedDirectory(_ segment: String) -> String? {
        let words = segment.split(separator: " ", omittingEmptySubsequences: true)
        guard let verb = words.first, verb == "cd" || verb == "pushd" else { return nil }
        let path = words.dropFirst().joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        let last = path.split(separator: "/").last.map(String.init) ?? path
        return last.isEmpty || last == "~" ? "home" : last
    }

    /// The step's program and arguments, without setup steps, leading `VAR=value`s or what follows a redirect or pipe.
    private static func program(_ segment: String) -> String? {
        var words = segment.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        // A loop's or test's own words (`for i in …`, `if [ … ]`, `done`) name nothing; `do`/`then`/`nohup` lead into the real step.
        while let word = words.first, ["do", "then", "else", "nohup", "time", "exec", "{", "("].contains(word) { words.removeFirst() }
        let setup: Set<String> = ["export", "source", ".", "set", "unset", "true", "echo", "sleep", "popd", "umask", "ulimit",
                                  "for", "while", "until", "if", "elif", "case", "done", "fi", "esac", "}", ")", "[", "[[", "test", "wait", "printf"]
        guard let verb = words.first, !setup.contains(verb) else { return nil }
        // `s=$(wc -l < f)` captures a value; it isn't the job.
        if isAssignment(verb), verb.contains("$(") || verb.contains("`") { return nil }
        while let word = words.first, isAssignment(word) { words.removeFirst() }
        if words.first == "env" { words.removeFirst(); while let word = words.first, isAssignment(word) { words.removeFirst() } }
        var kept: [String] = []
        for word in words {
            if word == "|" || word == "&" || word.hasPrefix(">") || word.hasPrefix("2>") || word.hasPrefix("&>") || word.hasPrefix("<") { break }
            kept.append(word)
        }
        let run = kept.joined(separator: " ")
        return run.isEmpty || run.hasPrefix("-") ? nil : run
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0 == "_" || $0.isLetter || $0.isNumber }
    }
}
