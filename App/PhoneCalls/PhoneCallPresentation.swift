import Foundation

nonisolated enum PhoneMark: Equatable, Sendable {
    case phone, warning, success, voicemail, missed, failed, ended, proposal

    var symbol: String {
        switch self {
        case .phone, .proposal: "phone.fill"
        case .warning: "exclamationmark"
        case .success: "checkmark"
        case .voicemail: "recordingtape"
        case .missed: "phone.arrow.down.left"
        case .failed: "xmark"
        case .ended: "phone.down.fill"
        }
    }

    static func outcome(_ outcome: PhoneOutcome?) -> Self {
        switch outcome {
        case .finished: .success
        case .voicemail: .voicemail
        case .noAnswer, .busy, .declined: .missed
        case .couldNotConnect, .noSuchNumber: .failed
        case .unknown, nil: .ended
        }
    }
}

nonisolated enum PhoneCallPresentation {
    enum Action: String, Equatable, Sendable {
        case again = "Call Again"
        case leave = "Leave a Message"
        case transcript = "Transcript"
        case share = "Share"
        var title: String {
            switch self {
            case .again: String(localized: "Call Again")
            case .leave: String(localized: "Leave a Message")
            case .transcript: String(localized: "Transcript")
            case .share: String(localized: "Share")
            }
        }
    }

    struct Fact: Identifiable, Equatable, Sendable {
        let id: String
        let value: String
        init(_ id: String, _ value: String) { self.id = id; self.value = value }
    }

    static func timer(from: Date, to: Date) -> String {
        let seconds = max(0, Int(to.timeIntervalSince(from)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func duration(_ seconds: Int) -> String {
        guard (60..<3600).contains(seconds) else { return phoneDuration(seconds) }
        return String(format: "%dm %02ds", seconds / 60, seconds % 60)
    }

    static func title(_ outcome: PhoneOutcome?, duration: Int?) -> String {
        switch outcome {
        case .finished: duration.map { String(localized: "Finished · ") + Self.duration($0) } ?? String(localized: "Finished")
        case .voicemail: String(localized: "Went to Voicemail")
        case .couldNotConnect, .noSuchNumber: String(localized: "Couldn't Connect")
        case let outcome?: phoneOutcomeTitle(outcome, duration: nil)
        case nil: String(localized: "Wrapping Up…")
        }
    }

    static func reason(_ call: PhoneCallRecord) -> String {
        switch call.outcome {
        case .finished: String(localized: "The call finished.")
        case .voicemail: call.straightToVoicemailNote ?? (call.messageLeft ? String(localized: "The assistant left a voicemail message.") : String(localized: "Voicemail answered the call."))
        case .noAnswer: call.localEnd == .youHungUp ? String(localized: "You hung up before anyone answered.") : String(localized: "Nobody answered the call.")
        case .busy: String(localized: "The other line was busy.")
        case .declined: String(localized: "The other side declined the call.")
        case .noSuchNumber: String(localized: "The phone number couldn't be reached because it doesn't exist.")
        case .couldNotConnect(let reason):
            if reason.hasPrefix("the ") { reason.prefix(1).uppercased() + reason.dropFirst() + "." }
            else { String(localized: "The call couldn't connect because of \(reason).") }
        case .unknown: String(localized: "The call ended before its outcome could be confirmed.")
        case nil: String(localized: "Checking how the call ended.")
        }
    }

    static func whatHappened(_ call: PhoneCallRecord) -> String {
        let answers = call.asked.compactMap { $0.answer.map { "“\($0)”" } }
        let fallback = reason(call) + (answers.isEmpty ? "" : String(localized: " You answered ") + answers.joined(separator: ", ") + ".")
        return call.summary ?? fallback
    }

    static func pickup(_ call: PhoneCallRecord) -> String? {
        guard call.outcome == .voicemail, let ring = call.ringSeconds else { return nil }
        let seconds = max(1, Int(ring.rounded()))
        return String(localized: "picked up in \(seconds) seconds")
    }

    static func facts(_ call: PhoneCallRecord, sendsResults: Bool) -> [Fact] {
        var facts: [Fact] = []
        if call.outcome == .voicemail {
            if let seconds = call.duration { facts.append(Fact(String(localized: "Duration"), duration(seconds))) }
            facts.append(Fact(String(localized: "Message Left"), call.messageLeft ? String(localized: "Yes") : String(localized: "No")))
        }
        let initiated = call.events.first { $0.name == "call.initiated" }?.occurredAt
        let unansweredRing = call.outcome == .noAnswer ? initiated.flatMap { start in
            call.endedAt.map { $0.timeIntervalSince(start) }
        } : nil
        if let ring = call.ringSeconds ?? unansweredRing {
            facts.append(Fact(call.outcome == .voicemail ? String(localized: "Answered After") : String(localized: "Rang For"), duration(Int(ring.rounded()))))
        }
        facts.append(Fact(String(localized: "Recording"), call.recorded ? String(localized: "On") : String(localized: "Off")))
        let delivery: String
        switch call.result {
        case .sent: delivery = String(localized: "Yes")
        case .pending: delivery = String(localized: "Waiting for Chat")
        case .failed: delivery = String(localized: "Not Sent")
        case .off: delivery = String(localized: "Off")
        case .none: delivery = sendsResults ? String(localized: "Waiting to Send") : String(localized: "Off")
        }
        facts.append(Fact(String(localized: "Sent to Chat"), delivery))
        return facts
    }

    static func actions(_ call: PhoneCallRecord) -> [Action] {
        if call.outcome == .voicemail && call.voicemailChoice == .hangUp { return [.again, .leave] }
        return [.again, .transcript, .share]
    }

    static func speaker(_ line: PhoneTranscript.Line) -> String {
        speaker(line, botName: nil, calleeName: nil, callingOwner: false)
    }

    static func speaker(_ line: PhoneTranscript.Line, botName: String?, calleeName: String?, callingOwner: Bool) -> String {
        switch line.speaker {
        case .assistant:
            let named = botName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return named.isEmpty ? String(localized: "Assistant") : named
        case .them:
            if callingOwner { return String(localized: "You (phone)") }
            let named = calleeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return named.isEmpty ? String(localized: "Them") : named
        case .you:
            return line.isAnswer == true ? String(localized: "You answered") : String(localized: "You told it")
        }
    }

    static func share(_ call: PhoneCallRecord, redacting key: String?) -> String {
        let outcome = title(call.outcome, duration: call.duration)
        let who = [call.name, phoneShown(call.to)].compactMap { $0 }.joined(separator: " · ")
        let questions = call.asked.map { String(localized: "\($0.question) → \($0.answer ?? String(localized: "Unanswered"))") }
        let transcript = call.shownLines.map { "\(speaker($0)): \($0.text)" }
        let text = ([outcome, who, "", String(localized: "Goal"), call.purpose, "", String(localized: "What happened"), whatHappened(call)]
            + (questions.isEmpty ? [] : ["", String(localized: "You were asked")] + questions)
            + ["", String(localized: "Transcript")] + transcript).joined(separator: "\n")
        guard let key, !key.isEmpty else { return text }
        return text.replacingOccurrences(of: key, with: "•••")
    }

    static func followsNewest(distanceFromBottom: CGFloat) -> Bool { distanceFromBottom <= 32 }
}
