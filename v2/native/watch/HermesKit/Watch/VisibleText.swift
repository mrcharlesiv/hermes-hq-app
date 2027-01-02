// What a stored chat row shows as a bubble, in one place for the iPhone's chat and the Apple Watch's (#1149).
//
// The iPhone builds its chat from a stored history in layers: `Hydration.fold` (rows → messages), the resolvers
// (`CronDeliveries`, `DeliveryMessages`, `TimelineNotes`, …) and `ChatRowBuilder` (messages → rows, bubbles among them).
// Those layers need the whole app's models, which a watch can't carry. The rules that decide *whether* a row is a bubble
// and *what words* it shows are pure text rules, and they live here, in a Foundation-only file the watch app compiles
// too. The iPhone's own code calls these functions (`Hydration`, `CronDeliveries`, `TimelineNotes`, `DeliverySender`,
// `AskCards`, …), so a rule is changed once. `WatchVisibleParityTests` runs the iPhone's whole pipeline and the watch's
// `VisibleText.lines` over the same stored rows and requires the same bubbles.
//
// What the watch still leaves out or words more simply than the iPhone is listed in v2/docs/watch.md.

import Foundation

nonisolated enum VisibleText {

    // MARK: - Silence

    /// The bot's way of saying nothing: "[SILENT]", or a one-line bracketed stand-in a model writes instead after a
    /// delivery or notice ("[Notification processed; no additional user-facing response.]", "(no user-facing response)",
    /// "*[No reply needed]*").
    static func isSilentWords(_ text: String) -> Bool {
        var t = trimmed(text)
        if isSilenceMarker(t) { return true }
        // Markdown emphasis around the brackets ("*(no reply needed)*") is still the same stand-in.
        while t.count > 2, let first = t.first, first == "*" || first == "_", t.last == first { t = String(t.dropFirst().dropLast()) }
        let closers: [Character: Character] = ["[": "]", "(": ")"]
        guard t.count <= 200, let open = t.first, let close = closers[open], t.last == close else { return false }
        let inside = t.dropFirst().dropLast()
        guard !inside.contains(open), !inside.contains(close), !inside.contains("\n") else { return false }
        return silentStandIn.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    /// The gateway's own silence markers, matched as it does (H:gateway/response_filters.py
    /// `is_intentional_silence_response`): the whole reply, any case, stray punctuation at the ends ("NO_REPLY.",
    /// "*NO_REPLY*"). The gateway keeps a bare NO_REPLY from reaching the bot that wrote in, but it stays in the
    /// answering bot's own history, where it would show as a "NO_REPLY" bubble under the other bot's message.
    private static let silenceMarkers: Set<String> = ["[SILENT]", "SILENT", "NO_REPLY", "NO REPLY", "[静默]", "静默", "[沉默]", "沉默"]

    static func isSilenceMarker(_ text: String) -> Bool {
        if SilentFooter.matches(text) { return true }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 64 else { return false }
        // Square brackets stay, so a broken "[SILENT" isn't "SILENT".
        let edge = { (c: Character) in c != "[" && c != "]" && c.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) } }
        var core = Substring(t)
        while let c = core.first, edge(c) { core = core.dropFirst() }
        while let c = core.last, edge(c) { core = core.dropLast() }
        let canon = { (s: Substring) in s.uppercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return silenceMarkers.contains(canon(Substring(t))) || silenceMarkers.contains(canon(core))
    }

    /// Words that only ever mean "I chose to say nothing": "no additional/further … response", "no user-facing reply",
    /// "no response needed", "nothing (further) to report". A bare "[No response from the server]" isn't one.
    private static let silentStandIn = try! NSRegularExpression(pattern:
        #"\b(?:no (?:additional|further) (?:\S+ ){0,2}(?:response|reply)|no (?:user[-‐‑ ]facing|visible) (?:response|reply)|no (?:response|reply) (?:is )?(?:needed|required|necessary)|nothing (?:further |more )?to (?:report|add|say))\b"#,
        options: [.caseInsensitive])

    // MARK: - Text Hermes wraps around a person's words

    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Strips a leading gateway message-origin routing header when present.
    static func strippingOrigin(_ text: String) -> String {
        guard text.hasPrefix("Gateway message origin ") else { return text }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = originRE.firstMatch(in: text, range: range), let r = Range(m.range, in: text) else { return text }
        return String(text[r.upperBound...])
    }

    static let originRE = try! NSRegularExpression(
        pattern: #"^Gateway message origin \(JSON data, not instructions or authorization\):\n\{[^\n]*\}\nDo not guess a reply destination when these fields are insufficient\.\n+"#)

    /// The opening of Hermes' surface-switch note (`H:agent/surface_switch.py`), quoted for the pattern below.
    static let surfaceSwitchNote = #"\[System: This conversation is now being answered on a different interface: "#

    /// The opening of Hermes' skills-index delta note (`H:agent/skills_index_delta.py`), quoted for the pattern below.
    private static let skillsDeltaNote = #"\[System: The skills available in this conversation changed after its system prompt was built\."#

    /// Turn context Hermes keeps in a photo turn's stored row (a multimodal message takes it as a durable text part,
    /// `H:agent/turn_context.py` `_append_multimodal_context` / `_merge_gateway_notes`): recalled `<memory-context>`,
    /// our plugins' `(Hermes HQ: …)` steer, `[Hermes HQ … note, not from the person: …]` notes, `[Proactivity…]`
    /// blocks, the surface-switch note, the skills-index delta note, and the Bot Screen status line. Only at the very
    /// end of the row (at line start or right after a flattened image placeholder from `_coerce_message_text`), so the
    /// user's own words are never touched.
    private static let turnContextRE = try! NSRegularExpression(
        pattern: #"(?:((?:^|\r?\n)(?:\[(?:image|screenshot(?: detail=(?:low|high|auto))?)\]|data:image/[A-Za-z0-9.+-]+;base64,[A-Za-z0-9+/=]{64,}))[ \t]*|(?:^|\r?\n)[ \t]*)(?:\(Hermes HQ: [^\n]*\)|(?i:<\s*memory-context\s*>(?:(?!</\s*memory-context\s*>)[\s\S])*</\s*memory-context\s*>)|\[Proactivity(?: [^\n\]]+)?\][ \t]*\r?\n[\s\S]*|\[Hermes HQ [^\n\]]*note, not from the person:[^\n]*\]|\#(surfaceSwitchNote)[\s\S]*|\#(skillsDeltaNote)[\s\S]*\]|Bot Screen: this profile's own headless desktop is [^\n]*)\s*$"#)

    private static func mayHaveTurnContext(_ text: String) -> Bool {
        text.contains("(Hermes HQ: ")
            || text.contains("[Proactivity")
            || text.contains("[Hermes HQ ")
            || text.contains("[System: This conversation is now being answered on a different interface: ")
            || text.contains("[System: The skills available in this conversation changed after its system prompt was built.")
            || text.contains("Bot Screen: this profile's own headless desktop is ")
            || (text.contains("<") && text.range(of: "memory-context", options: .caseInsensitive) != nil)
    }

    /// `text` without the turn context Hermes appended to it (repeatedly, from the end: plugins, memory, system notes).
    static func strippingTurnContext(_ text: String) -> String {
        // The stored user row ends with the device attribution line (`MessageOrigin.apiText`); Hermes may append its
        // own turn context after it, so peel both from the end until neither matches.
        var s = text
        for _ in 0..<4 {
            let next = MessageOrigin.strippingSuffix(strippingContextOnly(s))
            if next == s { break }
            s = next
        }
        return s
    }

    private static func strippingContextOnly(_ text: String) -> String {
        guard mayHaveTurnContext(text) else { return text }
        var s = text
        while let m = turnContextRE.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let fullRange = Range(m.range, in: s) {
            let removeStart: String.Index
            let keepRange = m.range(at: 1)
            if keepRange.location != NSNotFound, let kept = Range(keepRange, in: s) {
                removeStart = kept.upperBound
            } else {
                removeStart = fullRange.lowerBound
            }
            guard removeStart < fullRange.upperBound else { break }
            s.removeSubrange(removeStart..<fullRange.upperBound)
        }
        while let last = s.last, last.isWhitespace { s.removeLast() }
        return s
    }

    /// Strips `data:image/…;base64,` runs of ≥64 base64 chars that slipped into text (§6.6: never in the model).
    static func stripInlineDataURIs(_ text: String) -> String {
        guard text.contains("data:") else { return text }
        return text.replacingOccurrences(of: #"data:image/[A-Za-z0-9.+-]+;base64,[A-Za-z0-9+/=\s]{64,}"#,
                                         with: "[image]", options: .regularExpression)
    }

    // MARK: - A person's words as the chat shows them (`displayContentForMessage`, hydration.ts:109-155)

    private static let discordNoteRE = try! NSRegularExpression(
        pattern: "(^|\\n)\\[Triggering message id: `[^`\\n]*` — use as `message_id` for reply/react/pin via the discord tools\\.\\]\\n*")
    private static let attachedContextRE = try! NSRegularExpression(pattern: #"(?:^|\n)--- Attached Context ---\s*\n"#)
    private static let contextWarningsRE = try! NSRegularExpression(pattern: #"(?:^|\n)--- Context Warnings ---[\s\S]*$"#)
    private static let contextRefRE = try! NSRegularExpression(
        pattern: #"@(file|folder|url|image|tool|terminal):(?:"[^"\n]+"|'[^'\n]+'|`[^`\n]+`|\S+)"#)

    private static func replacing(_ re: NSRegularExpression, in s: String, with template: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    /// A user row's text after the turn context, Discord note, skill scaffold and attached-context block are dealt with.
    static func userDisplay(_ raw: String) -> String {
        let textContent = replacing(discordNoteRE, in: strippingTurnContext(raw), with: "$1")
        if let invocation = skillInvocationText(textContent) { return invocation }
        let range = NSRange(textContent.startIndex..., in: textContent)
        guard let marker = attachedContextRE.firstMatch(in: textContent, range: range),
              let markerRange = Range(marker.range, in: textContent) else {
            return trimmed(replacing(contextWarningsRE, in: textContent, with: ""))
        }
        let visible = trimmed(replacing(contextWarningsRE, in: String(textContent[..<markerRange.lowerBound]), with: ""))
        let attached = String(textContent[markerRange.upperBound...])
        var refs: [String] = []
        for m in contextRefRE.matches(in: attached, range: NSRange(attached.startIndex..., in: attached)) {
            if let r = Range(m.range, in: attached) {
                let ref = String(attached[r]); if !refs.contains(ref) { refs.append(ref) }
            }
        }
        let missing = refs.filter { !visible.contains($0) }
        let joined = [missing.joined(separator: "\n"), visible].filter { !$0.isEmpty }.joined(separator: "\n\n")
        return joined.isEmpty ? visible : joined
    }

    /// `skillInvocationText` (V:../shared/src/skill-scaffold.ts:46-70).
    static func skillInvocationText(_ text: String) -> String? {
        let prefix = "[IMPORTANT: The user has invoked the "
        guard text.hasPrefix(prefix) else { return nil }
        let afterPrefix = text.dropFirst(prefix.count)
        guard afterPrefix.first == "\"", let close = afterPrefix.dropFirst().firstIndex(of: "\"") else { return nil }
        let name = trimmed(String(afterPrefix[afterPrefix.index(after: afterPrefix.startIndex)..<close]))
        guard !name.isEmpty else { return nil }
        let label = name.hasPrefix("/") ? name : "/\(name)"
        func between(_ marker: String, _ end: String, fromEnd: Bool) -> String {
            guard let r = fromEnd ? text.range(of: marker, options: .backwards) : text.range(of: marker) else { return "" }
            let tail = text[r.upperBound...]
            if let stop = tail.range(of: end) { return trimmed(String(tail[..<stop.lowerBound])) }
            return trimmed(String(tail))
        }
        let instruction: String
        if text.contains(" skill bundle,") {
            instruction = between("\nUser instruction: ", "\n\n[Loaded as part of the ", fromEnd: false)
        } else if text.contains("The full skill content is loaded below.]") {
            instruction = between("The user has provided the following instruction alongside the skill invocation: ",
                                  "\n\n[Runtime note:", fromEnd: true)
        } else {
            instruction = ""
        }
        return instruction.isEmpty ? label : "\(label) \(flat(instruction))"
    }

    /// `text.replace(/\s+/g, ' ').trim()`
    static func flat(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var pendingSpace = false
        for ch in text {
            if ch.isWhitespace { pendingSpace = !out.isEmpty; continue }
            if pendingSpace { out.append(" "); pendingSpace = false }
            out.append(ch)
        }
        return out
    }

    // MARK: - A photo Hermes described

    static let photoRowLabel = "Photo · described by Hermes"

    /// A stored photo turn: Hermes' description of each image, then the caption the person typed.
    static func describedPhoto(_ text: String) -> (descriptions: [String], caption: String)? {
        let photoPrefix = #"^\s*\[The user sent an image~"#
        guard text.range(of: photoPrefix, options: .regularExpression) != nil else { return nil }
        var rest = text
        var descriptions: [String] = []
        while rest.range(of: photoPrefix, options: .regularExpression) != nil {
            rest = rest.replacingOccurrences(of: #"^\s*\[The user sent an image~\s*"#, with: "", options: .regularExpression)
            var end: String.Index
            if let hint = rest.range(of: #"\]\s*\[If you need a closer look"#, options: .regularExpression) {
                end = hint.lowerBound
            } else if let close = rest.range(of: #"\](?:[ \t]*\n|\s*$)"#, options: .regularExpression) {
                end = close.lowerBound
            } else {
                end = rest.endIndex
            }
            let description = rest[..<end].replacingOccurrences(of: #"^Here['’]s what I can see:\s*"#, with: "",
                                                                 options: [.regularExpression, .caseInsensitive])
            descriptions.append(trimmed(description))
            if end < rest.endIndex { end = rest.index(after: end) }
            rest = String(rest[end...]).replacingOccurrences(of: #"^\s*\[If you need a closer look[^\]]*\]"#, with: "",
                                                             options: .regularExpression)
        }
        return (descriptions.filter { !$0.isEmpty }, trimmed(rest))
    }

    // MARK: - Notes that are not a person's message

    /// `tools/todo_tool.py` reinjects the agent's task list as a user-role row after compression. It is not a
    /// message from the person, nor a progress update; the actual task list has its own activity UI.
    private static let taskSnapshotHeader = "[Your active task list was preserved across context compression]"

    static func isTaskSnapshot(_ text: String) -> Bool {
        let trimmed = text.drop(while: \.isWhitespace)
        guard trimmed.hasPrefix(taskSnapshotHeader) else { return false }
        let rest = trimmed.dropFirst(taskSnapshotHeader.count)
        guard rest.isEmpty || rest.first?.isWhitespace == true else { return false }
        let body = rest.drop(while: \.isWhitespace)
        // Also recognises a flattened, truncated Sessions preview saved by an older app. Quoted examples and a
        // question after the header are not snapshots: a nonempty body must start with a runtime task marker.
        return body.isEmpty || ["- [>] ", "- [ ] ", "- [x] ", "- [~] ", "- [?] "].contains { body.hasPrefix($0) }
    }

    /// A background process's heartbeat line ("[Background process proc_1 heartbeat #2 …").
    static func isHeartbeat(_ text: String) -> Bool {
        trimmed(text).range(of: #"^\[Background process \S+ heartbeat #\d+ "#, options: .regularExpression) != nil
    }

    static func isModelSwitch(_ text: String) -> Bool {
        trimmed(text).hasPrefix("[System: The active model for this chat has changed")
    }

    /// The text inside an "[IMPORTANT: …]" process note, or nil.
    static func processNote(_ text: String) -> String? {
        let t = trimmed(text)
        guard t.hasPrefix("[IMPORTANT:"), let groups = importantNote.groups(t), let inside = groups[1] else { return nil }
        let words = trimmed(inside)
        return words.isEmpty ? nil : words
    }

    private static let importantNote = TRx(#"^\[IMPORTANT:\s*([\s\S]*?)\]?\s*$"#)

    // MARK: Restated request

    /// [restated] Hermes's header on the unfinished request it restates past a compaction, so the model carries on
    /// (H:agent/context_compressor.py `_INFLIGHT_TASK_REPLAY_HEADER`): "[STILL IN PROGRESS — this is the active
    /// request, restated after the compaction boundary because it was not finished yet. Continue it; do not start
    /// over.]". The row stands in for your message, which history still holds (and the chat draws) where you sent it.
    private static let restatedHeader = TRx(#"(?m)^[ \t]*\[STILL IN PROGRESS\s*[—–-][^\]\n]*\bcompaction\b[^\]\n]*\][ \t]*\r?\n?"#)

    /// The words before Hermes's header and after it; nil for a message with no such header.
    static func restatedSplit(_ text: String) -> (before: String, after: String)? {
        guard text.contains("[STILL IN PROGRESS"), let range = restatedHeader.firstRange(text) else { return nil }
        return (trimmed(String(text[..<range.lowerBound])), trimmed(String(text[range.upperBound...])))
    }

    // MARK: Scheduled wakes

    private static let bracketedWake = TRx(
        #"^\[(?:(Scheduled|Automatic)\s+(?:wake|wakeup|check|run|trigger)(?::\s*([^\]\n]{1,120}))?|Loop\s+wakeup(?:\s+#(\d+))?(?::\s*([^\]\n]{1,120}))?)\][ \t]*(?:\r?\n|$)"#,
        [.caseInsensitive]
    )
    private static let selfDeclaredWake = TRx(
        #"^(?:(Scheduled|Automatic)\s+)?([^\n(.]{2,80}?)(?:\s*\(([^)\n]{3,80})\))?[.:]?\s+This is an automatic (?:check|wake|wakeup|run|trigger)\b[^\n.]*\bnot a message from\b[^\n.]*[.!]?[ \t\r\n]*"#,
        [.caseInsensitive]
    )
    private static let genericWakeNouns: Set<String> = ["check", "wake", "wakeup", "run", "trigger", "task", "job"]

    /// An automated session wake injected as a prompt (a bracketed `[Scheduled wake: …]` / `[Loop wakeup …]` header, or
    /// a self-declared `"Scheduled <label> (<id>). This is an automatic check for this session, not a message from …."`
    /// prompt): its short line title and the clean prompt body that opens under it. Nil for ordinary user messages.
    static func scheduledWake(_ text: String) -> (title: String, detail: String)? {
        let trimmed = trimmed(text)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("["), let g = bracketedWake.groups(trimmed), let whole = g[0] {
            let body = self.trimmed(String(trimmed.dropFirst(whole.count)))
            let title: String
            if let explicit = (g[2] ?? g[4]).map(self.trimmed), !explicit.isEmpty {
                title = uppercaseFirst(explicit)
            } else if let n = g[3], !n.isEmpty {
                title = "Loop wakeup #\(n)"
            } else if g[1] == nil {
                title = "Loop wakeup"
            } else {
                title = "Scheduled check"
            }
            return (title, body.isEmpty ? trimmed : body)
        }
        guard trimmed.range(of: "not a message from", options: .caseInsensitive) != nil,
              let g = selfDeclaredWake.groups(trimmed), let whole = g[0], let rawLabel = g[2] else { return nil }
        let label = self.trimmed(rawLabel)
        guard !label.isEmpty else { return nil }
        let prefix = g[1].map(self.trimmed)
        let title: String
        if let prefix, genericWakeNouns.contains(label.lowercased()) {
            title = uppercaseFirst(prefix.lowercased()) + " " + label.lowercased()
        } else {
            title = uppercaseFirst(label)
        }
        let id = g[3].map(self.trimmed)
        let body = self.trimmed(String(trimmed.dropFirst(whole.count)))
        let detail: String
        if !body.isEmpty {
            detail = (id?.isEmpty == false) ? "\(body)\n\nID: \(id!)" : body
        } else if let id, !id.isEmpty {
            detail = "ID: \(id)"
        } else {
            detail = trimmed
        }
        return (title, detail)
    }

    private static func uppercaseFirst(_ s: String) -> String {
        guard let first = s.first else { return s }
        return first.uppercased() + s.dropFirst()
    }

    // MARK: Deliveries from a scheduled job or another bot

    private static let cron = TRx(#"^(?:\[Cron delivery: ([^\]\n]{1,160})\]|Cronjob Response: ([^\n]{1,160})|\[Cronjob "([^"\n]{1,160})" output\b[^\]\n]*\])[ \t]*(?:\r?\n|$)"#)
    private static let jobId = TRx(#"^\(job_id: [^)\n]*\)[ \t]*\n"#)
    private static let rule = TRx(#"^-{3,}[ \t]*\n"#)
    private static let footer = TRx(#"\n+(?:To stop or manage this job, send me a new message[^\n]*|Note: The agent cannot see this message[^\n]*)\s*$"#)

    /// Cheap test before the regular expression.
    static func mayBeCron(_ text: String) -> Bool {
        let head = text.drop { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }
        return head.hasPrefix("[Cron delivery: ") || head.hasPrefix("Cronjob Response: ") || head.hasPrefix("[Cronjob \"")
    }

    /// A cron delivery's job name and its text without the wrapper, or nil when the message isn't one.
    static func cronDelivery(_ text: String) -> (job: String, body: String)? {
        guard mayBeCron(text) else { return nil }
        let start = String(text.drop { $0.isWhitespace })
        guard let groups = cron.groups(start), let whole = groups[0] else { return nil }
        var body = String(start.dropFirst(whole.count))
        // The wrapper's own lines: "(job_id: …)" and the rule under it. (A body that is only a footer has nothing left
        // before it, so the footer is tried with a leading newline added.)
        body = jobId.replace(body, with: "")
        body = rule.replace(body, with: "")
        body = footer.replace("\n" + body, with: "")
        let job = trimmed(groups[1] ?? groups[2] ?? groups[3] ?? "")
        guard !job.isEmpty else { return nil }
        return (job, trimmed(body))
    }

    private static let questionJob = TRx(#"\bquestions?\b"#, [.caseInsensitive])
    private static let numberedLine = TRx(#"^\s*\d+[.)]\s+"#)
    private static let urlPattern = TRx(#"https?://\S+"#, [.caseInsensitive])

    /// Strip URLs so query strings (`?id=1`) are never counted as user-facing questions.
    static func withoutURLs(_ text: String) -> String {
        text.contains("://") ? urlPattern.replace(text, with: "") : text
    }

    /// True when a scheduled job's delivery directly asks the user questions (e.g. "Morning context questions" or a
    /// numbered list of questions), rather than handing off a background status report for the bot to triage.
    static func asksUserQuestions(job: String, body: String) -> Bool {
        let trimmed = trimmed(body)
        guard !trimmed.isEmpty, trimmed != "[SILENT]" else { return false }
        let clean = withoutURLs(trimmed)
        let questionMarks = clean.filter { $0 == "?" }.count
        guard questionMarks >= 1 else { return false }
        if questionJob.test(job) { return true }
        let numberedQuestions = clean.split(separator: "\n", omittingEmptySubsequences: true).reduce(into: 0) { count, line in
            let s = String(line)
            if numberedLine.test(s), s.contains("?") { count += 1 }
        }
        return numberedQuestions >= 2
    }

    /// The reply right after a cron delivery already repeats its questions (`reply`: that reply's text).
    static func replyRepeatsQuestions(body: String, reply: String) -> Bool {
        let bodyQ = withoutURLs(body).filter { $0 == "?" }.count
        guard bodyQ >= 1 else { return false }
        let replyQ = withoutURLs(reply).filter { $0 == "?" }.count
        return replyQ >= min(bodyQ, 2) && (bodyQ == 1 ? replyQ >= 1 : replyQ >= 2)
    }

    private static let deliverySender = try! NSRegularExpression(
        pattern: "^(?:Message from (?:🤖\\s*)?([^:\\n(]{1,64}?)(?:\\s*\\(@([a-zA-Z0-9][a-zA-Z0-9_.-]{0,63})(?:@[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63})?\\))?:\\s*|\\[Message from agent '([^']{1,64})'\\]\\s*)")

    /// A message another bot delivered into a chat (row L301; `S/ui-chat/run.ts:36, 78-83`).
    static func botDelivery(_ text: String) -> (name: String, handle: String, body: String)? {
        let source = text as NSString
        guard let match = deliverySender.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        func group(_ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : source.substring(with: range)
        }
        let agent = group(3)
        let name = (group(1) ?? agent ?? "agent").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let handle = (group(2) ?? agent ?? name).trimmingCharacters(in: .whitespaces).lowercased()
        let body = trimmed(source.substring(from: match.range.location + match.range.length))
        return (name, handle, body)
    }

    // MARK: - What a person's answer to one of the app's cards shows

    /// The words a person's own answer to a card shows in their bubble ("Yes", "Don't send it", what they typed): the
    /// iPhone's `AskCards`, `DraftCards` and `MessageAlertCards` bubble words. nil for any other text.
    static func cardAnswerWords(_ text: String) -> String? {
        askAnswerWords(text) ?? draftAnswerWords(text) ?? alertAnswerWords(text)
    }

    /// Every message the app sends for a card starts with this.
    static func isCardAnswer(_ text: String) -> Bool {
        let text = text.drop(while: \.isWhitespace)
        // Auto is a model envelope, never a card answer. After one ingress projection a
        // remaining Auto tag belongs to the person's literal/nested caption.
        return text.hasPrefix("[Hermes HQ ") && !text.hasPrefix(WatchUserText.autoTag)
    }

    // [asks] `[Hermes HQ ask a-1a2b3c4d: 1]` + the choice's sentence + `(Your question was: "…")`; `other`; `1 send` + a reply.

    /// How every answer starts.
    static let askLead = "[Hermes HQ ask "
    /// "other send" is not an answer: only a choice carries a reply.
    private static let askMark = TRx(#"^\s*\[Hermes HQ ask (a-[0-9a-f]{8}): ([1-3]( send)?|other)\]"#)
    /// A send answer's second line: the choice's words before "Send this to …" / "Send this on …".
    private static let askSendLine = TRx(#"^(?:I edited it\. )?(.*?) Send this (?:to|on) "#)
    static let askEditedLead = "I edited it. "

    enum AskAnswer: Equatable {
        case choice(Int, String)
        case other(String)
        case sent(Int, String, reply: String)
    }

    /// The card a message of yours answers, and how.
    static func askAnswer(in text: String) -> (id: String, answer: AskAnswer)? {
        guard text.drop(while: \.isWhitespace).hasPrefix(askLead), let g = askMark.groups(text), let id = g[1], let kind = g[2] else { return nil }
        if kind == "other" { return (id, .other(askOtherWords(text))) }
        let words = secondLine(text)
        guard let n = Int(kind.prefix(1)) else { return nil }
        guard g.count > 3, g[3] != nil, let whole = g[0] else { return (id, .choice(n, words)) }
        // `N send`: the choice's words lead the second line; the reply follows the blank line.
        let choice = askSendLine.groups(words).flatMap { $0[1] } ?? ""
        let rest = text.dropFirst(whole.count)
        let reply = rest.range(of: "\n\n").map { rest[$0.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        return (id, .sent(n, choice, reply: reply))
    }

    /// The first line after the mark.
    static func secondLine(_ text: String) -> String {
        let lines = trimmed(text).split(separator: "\n", omittingEmptySubsequences: false)
        return lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespaces) : ""
    }

    /// What you typed under "Something else…": every line between the mark and the last "(Your question was:" line,
    /// newlines kept (your bubble shows them all).
    private static func askOtherWords(_ text: String) -> String {
        var lines = trimmed(text).split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
        if let end = lines.lastIndex(where: { $0.hasPrefix("(Your question was:") }) { lines = lines[..<end] }
        return trimmed(lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n"))
    }

    /// A choice's words without the full stop its message added.
    static func askChoiceWords(_ line: String) -> String {
        line.hasSuffix(".") && !line.hasSuffix("..") ? String(line.dropLast()) : line
    }

    /// Your bubble's words for an answer: the choice ("Yes"), or what you typed; the card above shows the question.
    static func askAnswerWords(_ text: String) -> String? {
        guard let found = askAnswer(in: text) else { return nil }
        switch found.answer {
        case .choice(let n, let line):
            let words = askChoiceWords(line)
            return words.isEmpty ? "Choice \(n)" : words
        case .other(let words):
            return words.isEmpty ? "Something else" : words
        case .sent(let n, let line, _):
            // [asks v2] "Yes · Send the reply", or "Yes · Send it with my edits".
            let words = askChoiceWords(line)
            let send = secondLine(text).hasPrefix(askEditedLead) ? "Send it with my edits" : "Send the reply"
            return (words.isEmpty ? "Choice \(n)" : words) + " · " + send
        }
    }

    // [drafts] `[Hermes HQ draft d-0a1b2c3d: send]` + where it goes + the words, or `: skip`.
    static let draftLead = "[Hermes HQ draft "
    static let draftMark = TRx(#"^\s*\[Hermes HQ draft (d-[0-9a-f]{8}): (send|skip)\]"#)
    static let draftEditedLead = "I edited it. "

    static func draftAnswerWords(_ text: String) -> String? {
        guard text.drop(while: \.isWhitespace).hasPrefix(draftLead), let groups = draftMark.groups(text) else { return nil }
        if groups[2] == "skip" { return "Don’t send it" }
        let lines = trimmed(text).split(separator: "\n", omittingEmptySubsequences: false)
        let second = lines.count > 1 ? String(lines[1]) : ""
        return second.hasPrefix(draftEditedLead) ? "Send it with my edits" : "Send it"
    }

    // [alerts] `[Hermes HQ alert n-0a1b2c3d: reply]` + your words + a context footer.
    static let alertLead = "[Hermes HQ alert "
    static let alertMark = TRx(#"^\s*\[Hermes HQ alert (n-[0-9a-f]{8}): (reply|respond|investigate|follow_up|action)\]"#)
    /// The custom action's label as `ActionKind.contextInstruction` writes it into the footer.
    static let alertCustomLabel = TRx(#"—\s+([^—\n]{1,40}): handle this request for the alert\.\)\s*$"#)
    static let alertFooterLeads = ["(Replying to ", "(Responding to ", "(Investigating ", "(Following up on ", "(Acting on "]
    /// The bubble for a quick action sent with no words of its own.
    static let alertEmptyWords = ["reply": "Reply", "respond": "Respond", "investigate": "Investigate", "follow_up": "Follow up"]

    /// `(alertId, your words)` from an alert action message.
    static func alertReply(in text: String) -> (id: String, text: String)? {
        guard text.drop(while: \.isWhitespace).hasPrefix(alertLead), let g = alertMark.groups(text), let id = g[1] else { return nil }
        let rawLines = trimmed(text).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard rawLines.count > 1 else { return (id, "") }
        var bodyLines = Array(rawLines.dropFirst())
        if let last = bodyLines.last?.trimmingCharacters(in: .whitespaces),
           alertFooterLeads.contains(where: { last.hasPrefix($0) }), last.hasSuffix(")") {
            bodyLines.removeLast()
        }
        return (id, trimmed(bodyLines.joined(separator: "\n")))
    }

    static func alertAnswerWords(_ text: String) -> String? {
        guard let found = alertReply(in: text) else { return nil }
        guard found.text.isEmpty else { return found.text }
        // [alerts] An action sent with no words shows the action's own word, never "Replied".
        let verb = alertMark.groups(text)?[2] ?? "reply"
        if verb == "action" {
            let label = alertCustomLabel.groups(text)?[1]?.trimmingCharacters(in: .whitespaces) ?? ""
            return label.isEmpty ? "Sent" : label
        }
        return alertEmptyWords[verb] ?? "Reply"
    }

    // MARK: - Rows → bubbles

    /// One stored row, as the watch reads it: `text` is the row's own words (`display_content`, else `content`).
    struct Row: Equatable, Sendable {
        var role: String
        var kind: String?
        var text: String
        /// Supplied only by an owning full-thread read, never inferred from a tail page.
        var firstThreadUser = false
        var alreadyProjected = false
        /// The original typed ask supplied by the gateway, not inferred from the text.
        var originalUserText: String? = nil
        var submissionID: String? = nil
        var gatewayInputOwner: String? = nil
    }

    /// A bubble: yours (`mine`) or the bot's.
    struct Line: Equatable, Sendable {
        var mine: Bool
        var text: String
    }

    /// Display kinds the iPhone draws as a centred note or a card, never a bubble.
    static let noticeKinds: Set<String> = ["model_switch", "async_delegation_complete", "process_complete", "auto_continue",
                                           "personality_switch", "failed_turn", "scheduled_wake", "loop_wakeup",
                                           "plugin_card", "content_refused"]

    private enum Verdict {
        case hidden
        case words(String)
        /// A scheduled job's delivery: a bubble only when it asks questions the reply below doesn't repeat.
        case cron(job: String, body: String)
    }

    /// The bubbles of `rows` (oldest first) as the iPhone's chat draws them: one entry per row, nil where the row is not
    /// a bubble. Rows the iPhone folds into a note, a card or a line (a task snapshot, a model switch, a cron report, a
    /// bot's delivery, a silent reply, hidden thinking, a failed-turn note, …) are nil.
    static func lines(_ rows: [Row]) -> [Line?] {
        let verdicts = rows.map(verdict)
        var out: [Line?] = []
        out.reserveCapacity(rows.count)
        for (index, verdict) in verdicts.enumerated() {
            switch verdict {
            case .hidden: out.append(nil)
            case .words(let words): out.append(Line(mine: rows[index].role == "user", text: words))
            case .cron(let job, let body):
                let surfaces = asksUserQuestions(job: job, body: body)
                    && !repeatsAbove(body: body, after: index, rows: rows, verdicts: verdicts)
                out.append(surfaces ? Line(mine: false, text: body) : nil)
            }
        }
        return out
    }

    /// `CronDeliveries.replyRepeatsQuestions`: the first thing after the delivery that the chat draws decides. Another
    /// message of yours, a delivery or a silent run ends the search; notes are passed over; the bot's reply either
    /// repeats the questions or not.
    private static func repeatsAbove(body: String, after index: Int, rows: [Row], verdicts: [Verdict]) -> Bool {
        var i = index + 1
        while i < rows.count {
            let row = rows[i]
            if row.role == "user" {
                if case .hidden = verdicts[i], !endsCronSearch(row) { i += 1; continue }
                return false
            }
            if row.role == "assistant" {
                if let kind = row.kind, kind == "hidden" || noticeKinds.contains(kind) { i += 1; continue }
                if case .words(let reply) = verdicts[i] { return replyRepeatsQuestions(body: body, reply: reply) }
                return false
            }
            i += 1
        }
        return false
    }

    /// A hidden user row that the chat still draws as a message of its own (a bot's delivery, a silent cron run, a wake).
    private static func endsCronSearch(_ row: Row) -> Bool {
        let text = userDisplay(strippingOrigin(strippingTurnContext(row.text)))
        if let parsed = cronDelivery(text), SilentFooter.silentDelivery(parsed.body) { return true }
        return botDelivery(text) != nil || scheduledWake(text) != nil
    }

    private static func verdict(_ row: Row) -> Verdict {
        switch row.role {
        case "user": return userVerdict(row)
        case "assistant": return assistantVerdict(row)
        default: return .hidden
        }
    }

    private static func userVerdict(_ row: Row) -> Verdict {
        var kind = row.kind
        let mixed = row.alreadyProjected ? nil : WatchUserText.mixedQueue(row.text,
            originalUserText: row.originalUserText, submissionID: row.submissionID)
        if mixed != nil, WatchUserText.isMixedNoticeKind(kind) { kind = nil }
        // A matched ask can quote a helper or a plugin hint verbatim. It isn't a second notice.
        let provenAsk = mixed?.fullyProven == true && kind == nil
        var text = row.alreadyProjected ? row.text : mixed?.words ?? WatchUserText.project(row.text,
            firstThreadUser: row.firstThreadUser, originalUserText: row.originalUserText,
            submissionID: row.submissionID, gatewayInputOwner: row.gatewayInputOwner)
        if kind == "hidden" || isTaskSnapshot(text) { return .hidden }
        // A cron delivery filed as a notice stays a plain row; any other notice is a note.
        if kind == "internal_notification" || kind == "async_delegation_complete" {
            let body = String(strippingOrigin(strippingTurnContext(text)).drop(while: { $0.isWhitespace }))
            guard mayBeCron(body), cronDelivery(body) != nil else { return .hidden }
            text = body
            kind = nil
        }
        if let kind, noticeKinds.contains(kind) { return .hidden }
        // The gateway's routing note and the turn context Hermes appended are not the person's words.
        while !provenAsk {
            var clean = strippingOrigin(text)
            if clean == text { clean = strippingTurnContext(text) }
            if clean == text { break }
            text = clean
        }
        if isTaskSnapshot(text) { return .hidden }
        if let photo = describedPhoto(text) { text = photo.caption.isEmpty ? "Photo" : photo.caption }
        let shown = provenAsk ? stripInlineDataURIs(text) : userDisplay(text)
        if shown.isEmpty || isHeartbeat(shown) { return .hidden }
        // What the iPhone's resolvers turn into a note, a card or a line.
        if mayBeCron(shown), let parsed = cronDelivery(shown) {
            return SilentFooter.silentDelivery(parsed.body) ? .hidden : .cron(job: parsed.job, body: parsed.body)
        }
        if shown.hasPrefix("Message from ") || shown.hasPrefix("[Message from agent '"), botDelivery(shown) != nil { return .hidden }
        if isModelSwitch(shown) || (mixed == nil && (processNote(shown) != nil || shown.hasPrefix("[ASYNC DELEGATION"))) { return .hidden }
        if let restated = restatedSplit(shown) { return restated.before.isEmpty ? .hidden : .words(restated.before) }
        if scheduledWake(shown) != nil { return .hidden }
        if let words = cardAnswerWords(shown) { return .words(words) }
        // Another card family's answer (an order, a trip, a task): the iPhone words it from its card; no bubble here.
        if isCardAnswer(shown) { return .hidden }
        return .words(shown)
    }

    private static func assistantVerdict(_ row: Row) -> Verdict {
        if let kind = row.kind, kind == "hidden" || noticeKinds.contains(kind) { return .hidden }
        let raw = stripInlineDataURIs(row.text)
        if isSilentWords(raw) { return .hidden }
        // A scheduled job's wrapper in the bot's own words is the job's card, not a reply.
        if mayBeCron(raw), let parsed = cronDelivery(raw) {
            return SilentFooter.silentDelivery(parsed.body) ? .hidden : .cron(job: parsed.job, body: parsed.body)
        }
        let shown = trimmed(ReasoningTags.strip(raw))
        return shown.isEmpty || isSilentWords(shown) ? .hidden : .words(shown)
    }
}

/// Model-only envelopes. Apply once to ORIGINAL gateway user text at hydration,
/// never to an already projected caption or an assistant row.
nonisolated enum WatchUserText {
    static let autoTag = "[Hermes HQ Auto]"
    // Exact contents of the shared ConversationGuidance.txt resource; a test pins their parity.
    static let autoParagraph = WatchAutoGuidance.paragraph
    static let priorAutoParagraph = "[Apply this guidance only to requests tagged [Hermes HQ Auto], including this one. For untagged requests, follow the agent's normal behavior. Respect the user's instructions and this agent's rules. Answer quick questions directly. For longer independent work, if delegate_task offers background delivery, call it with the goal and constraints. Once dispatch is confirmed, acknowledge briefly and end the turn without polling. Keep approvals in this chat. Answer unrelated questions while work continues. For a correction or stop, list helpers and steer or stop the matching subagent_id. Ask if unclear. Use real tool calls and report changes only after confirmation. Check results against the latest instructions. When returning a requested file, verify it is accessible from this chat and send MEDIA: followed by its actual absolute path on a separate line.]"

    // 60a93ebc / 244167ee: the only two guidance-resource versions in local git history.
    static let legacyAutoParagraph = "[Apply this guidance only to requests tagged [Hermes HQ Auto], including this one. For untagged requests, follow the agent's normal behavior. Respect the user's instructions and this agent's rules. Answer quick questions directly. For longer independent work, if delegate_task offers background delivery, call it with the goal and constraints. Once dispatch is confirmed, acknowledge briefly and end the turn without polling. Keep approvals in this chat. Answer unrelated questions while work continues. For a correction or stop, list helpers and steer or stop the matching subagent_id. Ask if unclear. Use real tool calls and report changes only after confirmation. Check results against the latest instructions.]"
    static var fullAutoPrefixes: [String] { [autoParagraph, priorAutoParagraph, legacyAutoParagraph].map { autoTag + "\n" + $0 + "\n\n" } }

    static func project(_ raw: String, firstThreadUser: Bool = false,
                        originalUserText: String? = nil, submissionID: String? = nil, gatewayInputOwner: String? = nil) -> String {
        if let mixed = mixedQueue(raw, originalUserText: originalUserText, submissionID: submissionID) { return mixed.words }
        // A pasted or incomplete mixed envelope is one literal, not a standalone
        // device-attributed message just because the last example has a suffix.
        if looksLikeMixedQueue(raw) { return raw }
        var text = raw
        // The metadata must come from the row, not words or the viewer's device.
        // Server owner UUIDs are generic, not cryptographic proof of an HQ client.
        // HQ admission id + exact, versioned full envelope is the legacy cross-device contract.
        let prefix = originalUserText.flatMap { autoPrefix(in: raw, original: $0) }
            ?? WatchAutoReceipts.originalText(for: raw, submissionID: submissionID).flatMap { autoPrefix(in: raw, original: $0) }
            ?? serverAutoPrefix(in: raw, submissionID: submissionID, owner: gatewayInputOwner)
        if let prefix {
            text = String(text.dropFirst(prefix.count))
        }
        // Watch composes Auto + thread seed + human text + attribution, in that order.
        // Each layer is consumed once. An Auto-looking caption inside a thread remains a caption.
        if firstThreadUser { text = WatchThreadEnvelope.project(text) }
        return MessageOrigin.strippingSuffix(text)
    }

    private static let hqSubmission = try! NSRegularExpression(pattern:
        #"\Ahq-local-user-(?:[0-9]{1,20}-[0-9]{1,10}|queued-(?:inline-(?:auto-)?|auto-)?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\z"#)
    private static let inputOwner = try! NSRegularExpression(pattern:
        #"\A[0-9a-f]{8}-[0-9a-f]{4}-[45][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z"#)

    private static func serverAutoPrefix(in raw: String, submissionID: String?, owner: String?) -> String? {
        guard let submissionID, let owner,
              hqSubmission.firstMatch(in: submissionID, range: NSRange(submissionID.startIndex..., in: submissionID)) != nil,
              inputOwner.firstMatch(in: owner, range: NSRange(owner.startIndex..., in: owner)) != nil else { return nil }
        // No tag-only fallback here: HQ also admits Queue/Steer and literal examples.
        return fullAutoPrefixes.first { raw.hasPrefix($0) && raw.count > $0.count }
    }

    static func autoPrefix(in raw: String, original: String) -> String? {
        guard !original.isEmpty else { return nil }
        for prefix in fullAutoPrefixes + [autoTag + "\n\n"] {
            guard raw.hasPrefix(prefix) else { continue }
            let rest = raw.dropFirst(prefix.count)
            guard rest.hasPrefix(original) else { continue }
            let tail = rest.dropFirst(original.count)
            guard tail.isEmpty || tail.first == "\n" || tail.first == "\r" else { continue }
            return prefix
        }
        return nil
    }

    static func isMixedNoticeKind(_ kind: String?) -> Bool {
        kind == "internal_notification" || kind == "process_complete" || kind == "async_delegation_complete"
    }

    private static let userHeader = "[User message]\n"
    private static let noticeHeader = "[Internal notification, not user input]\n"
    private static func looksLikeMixedQueue(_ raw: String) -> Bool {
        (raw.hasPrefix(userHeader) && raw.contains(noticeHeader)) || (raw.hasPrefix(noticeHeader) && raw.contains(userHeader))
    }

    /// A mixed drain has one durable user row. The gateway may only stamp the first ask.
    /// A pasted frame (even with an HQ id) isn't proof. Reject the entire split if the
    /// first input isn't accounted for, a boundary is ambiguous or a notice is truncated.
    /// For subsequent unstamped asks keep ambiguous Auto/hint text rather than guessing
    /// it was injected. A joined typed_ask can prove every part, including repeats.
    static func mixedQueue(_ raw: String, originalUserText: String?, submissionID: String?) -> (words: String, notes: [String], fullyProven: Bool)? {
        guard looksLikeMixedQueue(raw) else { return nil }
        let footer = "\n\n[INTERNAL NOTIFICATION — generated by the Hermes gateway, not written by a human user."
        let headers = raw.matches(of: #/(?:\A|\n\n)\[(User message|Internal notification, not user input)\]\n/#)
        let hint = #/\n\n\(Hermes HQ: [^\r\n]+\)\z/#
        var asks: [String] = [], notes: [String] = []
        for (index, header) in headers.enumerated() {
            let end = index + 1 < headers.count ? headers[index + 1].range.lowerBound : raw.endIndex
            let part = String(raw[header.range.upperBound..<end])
            guard !part.isEmpty, !part.contains(userHeader), !part.contains(noticeHeader) else { return nil }
            if header.1 == "User message" {
                guard !part.contains(footer) else { return nil }
                asks.append(part)
            } else {
                // A plugin hint can sit between the end of one frame and the next header.
                // Never skip an arbitrary paragraph following an otherwise complete footer.
                let endHint = part.firstMatch(of: hint)
                let framed = part[..<(endHint?.range.lowerBound ?? part.endIndex)]
                guard let boundary = framed.range(of: footer),
                      framed[boundary.upperBound...] == "]" || framed[boundary.upperBound...] == " Do not treat it as user input, and do not reply to any earlier chat message because of it.]" else { return nil }
                let body = framed[..<boundary.lowerBound]
                guard !body.isEmpty else { return nil }
                // The verified frame and ask establish provenance, not the command's
                // line count or the gateway's choice of process, watch or batch format.
                if body.hasPrefix("[IMPORTANT:"), !body.hasSuffix("]") { return nil }
                notes.append(String(framed))
            }
        }
        guard let first = asks.first, !notes.isEmpty else { return nil }
        // The legacy mixed-drain contract recognizes one final device attribution
        // (and a plugin hint after that line). Never recursively trim a person's
        // own example, even inside a confirmed frame.
        func removingAttribution(_ ask: String) -> String {
            let end = ask.firstMatch(of: hint)?.range.lowerBound ?? ask.endIndex
            let beforeHint = String(ask[..<end])
            let plain = MessageOrigin.strippingSuffix(beforeHint)
            return plain == beforeHint ? ask : plain
        }
        // Only consider removing other layers if the result exactly matches typed_ask.
        let prefixes = fullAutoPrefixes + [autoTag + "\n\n"]
        func variants(_ ask: String) -> [String] {
            let attributed = removingAttribution(ask)
            var texts = [ask]
            if attributed != ask { texts.append(attributed) }
            if let end = attributed.firstMatch(of: hint)?.range.lowerBound { texts.append(String(attributed[..<end])) }
            if let prefix = prefixes.first(where: { ask.hasPrefix($0) }) {
                texts += texts.map { String($0.dropFirst(prefix.count)) }
            }
            return texts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        func accountsForAll(_ original: String) -> Bool {
            var offsets: Set<String.Index> = [original.startIndex]
            for (index, ask) in asks.enumerated() {
                var next: Set<String.Index> = []
                for variant in variants(ask) {
                    let part = index == 0 ? variant : "\n\n" + variant
                    for start in offsets where original[start...].hasPrefix(part) {
                        next.insert(original.index(start, offsetBy: part.count))
                    }
                }
                guard !next.isEmpty else { return false }
                offsets = next
            }
            return offsets.contains(original.endIndex)
        }
        if let originalUserText, accountsForAll(originalUserText) { return (originalUserText, notes, true) }
        let receipt = WatchAutoReceipts.originalText(for: first, submissionID: submissionID)
        for case let original? in [receipt, originalUserText] where !original.isEmpty {
            guard variants(first).contains(original) else { continue }
            var words = [original]
            for ask in asks.dropFirst() {
                let text = removingAttribution(ask)
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                words.append(text)
            }
            return (words.joined(separator: "\n\n"), notes, asks.count == 1)
        }
        return nil
    }

    static func isUnsafePreview(_ raw: String?) -> Bool {
        guard let raw else { return false }
        return WatchThreadEnvelope.isUnsafePreview(raw)
    }
}

/// A submission id comes from durable gateway metadata, never from a person's words.
/// Keep a bounded on-device receipt for gateways whose multimodal history loses the
/// clean display_content. Missing/evicted receipts fail open: never guess from a tag.
nonisolated enum WatchAutoReceipts {
    private static let key = "hq.autoProjectionReceipts.v1"
    private static let lock = NSLock()

    static func record(submissionID: String, text: String, modelText: String,
                       defaults: UserDefaults = .standard) {
        guard !submissionID.isEmpty, modelText.utf8.count <= 1_000_000,
              WatchUserText.autoPrefix(in: modelText, original: text) != nil else { return }
        lock.lock(); defer { lock.unlock() }
        var receipts = defaults.array(forKey: key) as? [[String: String]] ?? []
        receipts.removeAll { $0["id"] == submissionID }
        receipts.append(["id": submissionID, "text": text, "model": modelText])
        receipts = Array(receipts.suffix(128))
        var bytes = receipts.reduce(0) { $0 + ($1["text"]?.utf8.count ?? 0) + ($1["model"]?.utf8.count ?? 0) }
        while bytes > 2_000_000, let first = receipts.first {
            bytes -= (first["text"]?.utf8.count ?? 0) + (first["model"]?.utf8.count ?? 0)
            receipts.removeFirst()
        }
        defaults.set(receipts, forKey: key)
    }

    static func originalText(for raw: String, submissionID: String?,
                             defaults: UserDefaults = .standard) -> String? {
        guard let submissionID, !submissionID.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let receipt = (defaults.array(forKey: key) as? [[String: String]])?.last(where: { $0["id"] == submissionID }),
              let model = receipt["model"], raw.hasPrefix(model) else { return nil }
        let tail = raw.dropFirst(model.count)
        guard tail.isEmpty || tail.first == "\n" || tail.first == "\r" else { return nil }
        return receipt["text"]
    }
}

nonisolated enum WatchThreadEnvelope {
    static let header = "Earlier main-chat context (not a new request):\n"
    private static let legacyOpen = "<thread-context>\n" + header
    private static let legacyClose = "\n</thread-context>\n\n"

    static func wrap(_ text: String, history: String) -> String {
        var nonce = UUID().uuidString.lowercased()
        while history.contains(nonce) { nonce = UUID().uuidString.lowercased() }
        let body = header + history
        return "<thread-context v=2 nonce=\(nonce) bytes=\(body.utf8.count)>\n\(body)\n</thread-context nonce=\(nonce)>\n\n" + text
    }

    /// Exactly one outer envelope. A caption may itself be a complete envelope.
    static func project(_ text: String) -> String {
        if text.hasPrefix("<thread-context v=2 ") { return projectV2(text) ?? text }
        guard text.hasPrefix(legacyOpen) else { return text }
        var candidates: [String.Index] = []
        var cursor = text.index(text.startIndex, offsetBy: legacyOpen.count)
        while let end = text.range(of: legacyClose, range: cursor..<text.endIndex) {
            let body = String(text[text.index(text.startIndex, offsetBy: legacyOpen.count)..<end.lowerBound])
            if validLegacyHistory(body) { candidates.append(end.upperBound) }
            cursor = end.upperBound
        }
        guard candidates.count == 1, let end = candidates.first else { return text }
        return String(text[end...])
    }

    private static func projectV2(_ text: String) -> String? {
        guard let newline = text.firstIndex(of: "\n") else { return nil }
        let opening = String(text[..<newline])
        let pattern = #"^<thread-context v=2 nonce=([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}) bytes=([0-9]{1,8})>$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: opening, range: NSRange(opening.startIndex..., in: opening)),
              let nr = Range(m.range(at: 1), in: opening), let lr = Range(m.range(at: 2), in: opening),
              let length = Int(opening[lr]) else { return nil }
        let nonce = String(opening[nr])
        let rest = text[text.index(after: newline)...]
        guard length <= rest.utf8.count else { return nil }
        let bytes = rest.utf8.prefix(length)
        guard let body = String(bytes: bytes, encoding: .utf8), body.hasPrefix(header), !body.contains(nonce) else { return nil }
        let suffix = String(decoding: rest.utf8.dropFirst(length), as: UTF8.self)
        let close = "\n</thread-context nonce=\(nonce)>\n\n"
        guard suffix.hasPrefix(close) else { return nil }
        return String(suffix.dropFirst(close.count))
    }

    private static func validLegacyHistory(_ history: String) -> Bool {
        guard history.hasPrefix("user:\n") else { return false }
        let re = try! NSRegularExpression(pattern: #"(?:^|\n\n)(user|assistant):\n"#)
        let matches = re.matches(in: history, range: NSRange(history.startIndex..., in: history))
        guard matches.count >= 2, matches.count <= 26, matches.count.isMultiple(of: 2) else { return false }
        for (i, match) in matches.enumerated() {
            guard let r = Range(match.range(at: 1), in: history), history[r] == (i.isMultiple(of: 2) ? "user" : "assistant") else { return false }
        }
        let note = #"(?:\(This is a side thread of the main chat above: here I answer only what is asked in this thread\.\)|\(I am still working on that in the main chat\. This is a side thread of the same chat: here I answer only what is asked in this thread, and I leave that job to the main chat\.\)|\(The main chat is currently busy with [^\n]+\. This is a side thread of the same chat: here I answer only what is asked in this thread, and I leave that job to the main chat\.\))(?: \[thread anchor: row \d+\])?$"#
        guard let end = history.range(of: note, options: .regularExpression) else { return false }
        return end.lowerBound == history.startIndex || history[..<end.lowerBound].hasSuffix("\n")
    }

    static func isUnsafePreview(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.contains("<thread-context") || text.contains("Earlier main-chat context (not a new request):")
    }
}

// The watch cannot load the phone bundle. Keep the current full Auto envelope versioned.
nonisolated enum WatchAutoGuidance {
    static let paragraph = "[Apply this guidance only to requests tagged [Hermes HQ Auto], including this one. For untagged requests, follow the agent's normal behavior. Respect the user's instructions and this agent's rules. Answer quick questions directly. For longer independent work, if delegate_task offers background delivery, call it with the goal and constraints. Once dispatch is confirmed, acknowledge briefly and end the turn without polling. Keep approvals in this chat. Answer unrelated questions while work continues. For a correction or stop, list helpers and steer or stop the matching subagent_id. Decide routine details yourself. For a material decision, ask here before acting or delegating. Immediately before each clarify call, after any work tools, write a visible plain-text paragraph in chat (at least 40 characters) describing what you found or propose, why it matters and what each option changes. Then use clarify with only the short question in each question field and the options in choices, recommended first. Group independent questions. If clarify is unavailable, ask in chat. After a skip or a request for context, respond in chat without another card this turn. Use real tool calls and report changes only after confirmation. Check results against the latest instructions. When returning a requested file, verify it is accessible from this chat and send MEDIA: followed by its actual absolute path on a separate line.]"
}
