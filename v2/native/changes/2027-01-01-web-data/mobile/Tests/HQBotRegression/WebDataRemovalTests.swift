import Foundation
import Testing
@testable import HermesHQNative

/// Run alone (a fresh process, no web view yet) this is the sign-out that used to end the app inside WebKit.
@Suite("Web data removal", .serialized)
@MainActor
struct WebDataRemovalTests {
    @Test func removalBeforeAnyPageWasShownAnswers() async {
        for _ in 0..<5 {
            await withCheckedContinuation { (answered: CheckedContinuation<Void, Never>) in
                WebDataRemoval.remove(UUID()) { _ in answered.resume() }
            }
        }
    }
}
