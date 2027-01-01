import Foundation
import Testing
@testable import HermesHQNative

/// A draft waits on the device before its alert is posted, so a slow alert must not hold up what the bot hears.
@MainActor struct DraftSlowAlertTests {
    private let draft = DeviceAccess.Draft(id: String(repeating: "e", count: 32), kind: "email", to: ["ann@example.com"], cc: [],
                                           subject: "Lunch", body: "Is Tuesday fine?", bot: "Otto", createdAt: .now)

    @Test func aSlowAlertDoesNotHoldTheAnswerBack() async {
        let started = ContinuousClock.now
        let posted = await DraftsStore.notify(draft, within: 1) { _ in
            // iOS's own calls can't be cancelled, so this one goes on as well.
            _ = await Task { try? await Task.sleep(for: .seconds(20)) }.value
            return true
        }
        #expect(!posted)
        #expect(ContinuousClock.now - started < .seconds(15))
    }

    @Test func anAlertInTimeSaysWhetherItWasPosted() async {
        #expect(await DraftsStore.notify(draft, within: 10) { _ in true })
        #expect(await DraftsStore.notify(draft, within: 10) { _ in false } == false)
    }
}
