import Foundation
import Testing
@testable import HermesHQNative

/// The add-on hands a Device Access request out again until its answer arrives. One that changes something is carried
/// out once, however often it comes. An email draft stands for all of them here: it needs no iOS permission, and one
/// that was sent (so it's gone from the waiting ones) shows when the work is done a second time.
@Suite(.serialized) @MainActor struct DeviceAccessRepeatTests {
    /// hermes-hq-push's side: a request waits until its answer arrives.
    @MainActor private final class StandIn {
        var waiting: [[String: Any]]
        var answers: [[String: Any]] = []
        var losesAnswers = true

        init(_ id: String, op: String = "drafts.create", args: [String: Any]) {
            waiting = [["id": id, "op": op, "profile": "otto", "args": args]]
        }

        convenience init(_ id: String, to: String) {
            self.init(id, args: ["kind": "email", "to": [to], "subject": "Lunch", "body": "Is Tuesday fine?"])
        }

        func call(_ path: String, _ method: String, _ body: [String: Any]?) -> (status: Int, body: [String: Any]?) {
            if path.hasSuffix("/pending") { return (200, ["requests": waiting]) }
            guard path.contains("/results/") else { return (200, [:]) }
            if losesAnswers { return (0, nil) }
            answers.append(body ?? [:])
            waiting.removeAll { path.hasSuffix($0["id"] as? String ?? "?") }
            return (200, ["ok": true, "accepted": true])
        }
    }

    private let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let suite = "hq.tests.device-repeat." + UUID().uuidString
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    private func share(_ on: Bool = true) {
        var settings = DeviceAccess.Settings()
        settings.set(.drafts, "email", on: on)
        settings.set(.reminders, "read", on: true)
        settings.save(defaults)
    }

    /// One fetch with this gateway signed in.
    private func fetch(_ center: DeviceAccessCenter, _ gateway: StandIn, owner: String = "owner-a") async {
        let push = PushRegistrar.shared
        let previousOwner = push.owner, previousCall = push.call
        defer { push.setOwner(previousOwner); push.call = previousCall }
        push.setOwner(owner)
        push.call = { path, method, body in gateway.call(path, method, body) }
        await center.fetch()
    }

    @Test func aLostAnswerGoesAgainAndTheWorkIsNotDoneTwice() async throws {
        defer { DraftsStore.discard(id) }
        share()
        let center = DeviceAccessCenter(defaults: defaults), gateway = StandIn(id, to: "ann@example.com")
        await fetch(center, gateway)
        #expect(DraftsStore.find(id) != nil)
        #expect(center.recent.map(\.status) == [DeviceAccess.LogEntry.undelivered])
        DraftsStore.discard(id)          // the person sent it
        await fetch(center, gateway)     // asked again, and the answer is lost again
        #expect(DraftsStore.find(id) == nil, "the same draft came back")
        gateway.losesAnswers = false
        await fetch(center, gateway)
        #expect(DraftsStore.find(id) == nil, "the same draft came back")
        #expect(gateway.answers.count == 1 && gateway.waiting.isEmpty)
        let answer = try #require(gateway.answers.first)
        #expect(answer["status"] as? String == "done")
        #expect((answer["result"] as? [String: Any])?["draft"] as? String == "waiting", "its own answer, not a stand-in")
        #expect(center.recent.map(\.status) == ["done"])
    }

    /// The answer was only in memory, so after a relaunch the bot hears to check. Never "done".
    @Test func afterARelaunchTheBotHearsToCheck() async throws {
        defer { DraftsStore.discard(id) }
        share()
        let gateway = StandIn(id, to: "ann@example.com")
        await fetch(DeviceAccessCenter(defaults: defaults), gateway)
        #expect(DraftsStore.find(id) != nil)
        DraftsStore.discard(id)
        gateway.losesAnswers = false
        let relaunched = DeviceAccessCenter(defaults: defaults)
        await fetch(relaunched, gateway)
        #expect(DraftsStore.find(id) == nil, "the same draft came back")
        let answer = try #require(gateway.answers.first)
        #expect(answer["status"] as? String == "failed")
        #expect((answer["error"] as? String)?.contains("check before asking again") == true)
        #expect(relaunched.recent.map(\.status) == [DeviceAccess.LogEntry.undelivered], "the real answer never got out")
    }

    /// iOS ends the app right after the work, before anything is noted about its answer.
    @Test func anAppThatEndsDuringTheWorkDoesNotDoItAgain() async throws {
        defer { DraftsStore.discard(id) }
        share()
        let running = suite, left = suite + ".left"
        let watch = NotificationCenter.default.addObserver(forName: DraftsStore.changed, object: nil, queue: nil) { _ in
            // The draft was added just now: what is saved at this moment is all a relaunch finds.
            guard let now = UserDefaults(suiteName: running), let saved = UserDefaults(suiteName: left) else { return }
            for (key, value) in now.dictionaryRepresentation() where key.hasPrefix("hq.deviceAccess") {
                saved.set(value, forKey: key)
            }
        }
        let gateway = StandIn(id, to: "ann@example.com")
        await fetch(DeviceAccessCenter(defaults: defaults), gateway)
        NotificationCenter.default.removeObserver(watch)
        #expect(DraftsStore.find(id) != nil)
        DraftsStore.discard(id)
        gateway.losesAnswers = false
        let saved = try #require(UserDefaults(suiteName: left))
        await fetch(DeviceAccessCenter(defaults: saved), gateway)
        #expect(DraftsStore.find(id) == nil, "the same draft came back")
        let answer = try #require(gateway.answers.first)
        #expect(answer["status"] as? String == "failed")
    }

    /// The same id from another gateway is another request: its work is done, and it never gets the first one's answer.
    @Test func anotherGatewayWithTheSameIdGetsItsOwnWork() async {
        defer { DraftsStore.discard(id) }
        share()
        let center = DeviceAccessCenter(defaults: defaults), first = StandIn(id, to: "ann@example.com")
        await fetch(center, first, owner: "owner-a")
        #expect(DraftsStore.find(id)?.to == ["ann@example.com"])
        let other = StandIn(id, to: "ben@example.com")
        other.losesAnswers = false
        await fetch(center, other, owner: "owner-b")
        #expect(DraftsStore.find(id)?.to == ["ben@example.com"])
        #expect(other.answers.first?["status"] as? String == "done")
        // Back at the first one: its own answer still waited, and its work isn't done again.
        first.losesAnswers = false
        await fetch(center, first, owner: "owner-a")
        #expect(DraftsStore.find(id)?.to == ["ben@example.com"])
        #expect(first.answers.first?["status"] as? String == "done")
    }

    /// Which requests this is for: all that change something, and no others. None has its details, so nothing is added.
    @Test func onlyRequestsThatChangeSomethingAreRemembered() async throws {
        var settings = DeviceAccess.Settings()
        for kind in [DeviceAccess.Kind.reminders, .calendar, .alarms, .music, .drafts] {
            settings.set(kind, Set(kind.scopes.map(\.key)), on: true)
        }
        settings.save(defaults)
        for op in DeviceAccess.changingOps.sorted() + ["calendar.list", "reminders.list"] {
            let gateway = StandIn(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(), op: op, args: [:])
            await fetch(DeviceAccessCenter(defaults: defaults), gateway)
            gateway.losesAnswers = false
            await fetch(DeviceAccessCenter(defaults: defaults), gateway)
            let error = try #require(gateway.answers.first?["error"] as? String)
            #expect(error.contains("check before asking again") == DeviceAccess.changingOps.contains(op), "\(op): \(error)")
        }
    }

    /// Nothing was started while its switch was off, so the request still runs once the switch is on.
    @Test func aRequestThatWasOnlyRefusedStillRuns() async {
        defer { DraftsStore.discard(id) }
        share(false)
        let center = DeviceAccessCenter(defaults: defaults), gateway = StandIn(id, to: "ann@example.com")
        await fetch(center, gateway)
        #expect(DraftsStore.find(id) == nil)
        share()
        gateway.losesAnswers = false
        await fetch(center, gateway)
        #expect(DraftsStore.find(id) != nil)
        #expect(gateway.answers.first?["status"] as? String == "done")
    }
}
