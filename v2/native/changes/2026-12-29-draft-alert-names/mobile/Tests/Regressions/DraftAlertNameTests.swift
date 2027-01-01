import Foundation
import Testing
@testable import HermesHQNative

/// A draft's alert names the contact, not the phone number or email address the bot wrote it to.
@MainActor struct DraftAlertNameTests {
    @MainActor private final class Asked { var list: [String] = [] }

    private func draft(_ to: [String], kind: String = "text") -> DeviceAccess.Draft {
        DeviceAccess.Draft(id: String(repeating: "d", count: 32), kind: kind, to: to, cc: [], subject: nil,
                           body: "Are you free on Friday", bot: "Otto", createdAt: .now)
    }

    private func people(_ names: String...) -> DeviceAccess.Answer {
        .contacts(names.map { DeviceAccess.Contact(name: $0) }, more: false)
    }

    @Test func oneMatchShowsTheContactsName() async {
        let asked = Asked()
        let lookup: @MainActor (String) async -> DeviceAccess.Answer = { asked.list.append($0); return self.people("Juno") }
        #expect(await DraftsStore.alertBody(draft(["555-0142"]), lookup: lookup) == "To Juno: Are you free on Friday")
        #expect(await DraftsStore.alertBody(draft(["juno@example.com"], kind: "email"), lookup: lookup) == "To Juno: Are you free on Friday")
        #expect(await DraftsStore.alertBody(draft(["555-0142", "555-0143"]), lookup: lookup) == "To Juno & 1 more: Are you free on Friday")
        #expect(asked.list == ["555-0142", "juno@example.com", "555-0142"], "only the one the alert names is looked up")
    }

    @Test func withoutOneClearMatchTheNumberStays() async {
        let answers: [DeviceAccess.Answer] = [people(), people("Juno", "Wren"), people(""), .failed("Contacts couldn’t be read."),
                                              .unavailable(DeviceAccess.notAllowedWords(.contacts))]
        for answer in answers {
            #expect(await DraftsStore.alertBody(draft(["555-0142"]), lookup: { _ in answer }) == "To 555-0142: Are you free on Friday")
        }
    }

    @Test func aNameIsNotLookedUp() async {
        let asked = Asked()
        let body = await DraftsStore.alertBody(draft(["Ivy"])) { asked.list.append($0); return self.people("Juno") }
        #expect(body == "To Ivy: Are you free on Friday" && asked.list.isEmpty)
    }

    @Test func slowContactsDontHoldTheAlertBack() async {
        let started = ContinuousClock.now
        let body = await DraftsStore.alertBody(draft(["555-0142"])) { _ in
            // Contacts' own reads can't be cancelled, so this one goes on as well.
            _ = await Task { try? await Task.sleep(for: .seconds(20)) }.value
            return self.people("Juno")
        }
        #expect(body == "To 555-0142: Are you free on Friday")
        #expect(ContinuousClock.now - started < .seconds(15))
    }

    /// The real lookup. A fresh simulator was never asked for Contacts, and a draft doesn't ask either.
    @Test(.enabled(if: ContactsLookup.permission == .notAsked), .timeLimit(.minutes(1)))
    func withoutPermissionNothingIsAsked() async {
        #expect(await ContactsLookup.search("555-0142", fields: []) == .unavailable(DeviceAccess.notAllowedWords(.contacts)))
        #expect(await DraftsStore.alertBody(draft(["555-0142"])) == "To 555-0142: Are you free on Friday")
        #expect(ContactsLookup.permission == .notAsked)
    }
}
