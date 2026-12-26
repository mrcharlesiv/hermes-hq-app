import Observation
import UserNotifications
import WatchKit

@MainActor @Observable final class WatchNotificationRouter {
    static let shared = WatchNotificationRouter()
    struct Delivery: Equatable, Sendable {
        let id = UUID()
        let target: WatchNotificationTarget?
    }
    var delivery: Delivery?
}

/// Installed before launch completes so a cold notification tap is retained until the root is mounted.
@MainActor final class WatchApplicationDelegate: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching() {
        UNUserNotificationCenter.current().delegate = self
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-WatchAsksNotificationProbe") {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable _, _ in }
        }
        #endif
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        // Legacy allow/deny actions are review-only too. Dismissal must not navigate or send anything.
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { completionHandler(); return }
        let target = WatchNotificationTarget(response.notification.request.content.userInfo)
        Task { @MainActor in WatchNotificationRouter.shared.delivery = .init(target: target) }
        completionHandler()
    }
}
