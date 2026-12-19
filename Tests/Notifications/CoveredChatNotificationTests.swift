import Testing
import UIKit
import UserNotifications
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct CoveredChatNotificationTests {
    private let stored = "20261003_101500_ab12cd"
    private let other = "20261003_101600_ef34ab"

    private func chat(_ model: AppModel) -> LiveChatSession {
        let client = FakeGatewayClient()
        let chat = LiveChatSession(client: client, account: client.account, profile: "ivy", storedSessionId: stored,
                                   title: "", head: nil, cache: makeTempCache(), resolveSessionId: nil)
        chat.runtimeSessionId = "runtime-a"
        chat.observing = true
        model.wire(chat)
        model.focusedChat = chat
        model.notificationsFocus(runtime: chat.runtimeSessionId, stored: stored)
        return chat
    }

    private func reply(_ session: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Ivy"
        content.body = "The demo is ready."
        content.userInfo = ["dispatch": ["kind": "turnDone", "session": session, "profile": "ivy"]]
        return content
    }

    @Test(arguments: [false, true]) func coveredChatPresentsReply(banners: Bool) {
        let prefs = UserDefaults.standard.object(forKey: NotificationPrefs.bannersKey)
        let hub = NotificationHub.shared
        let previous = (hub.viewing, hub.viewingStored, hub.foreground, hub.window)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        hub.foreground = { true }
        hub.window = { window }
        NotificationPrefs.setBanners(banners)
        defer {
            ReplyPeek.shared.dismiss(up: true)
            UserDefaults.standard.set(prefs, forKey: NotificationPrefs.bannersKey)
            (hub.viewing, hub.viewingStored, hub.foreground, hub.window) = previous
        }
        let model = AppModel()
        let chat = chat(model)
        #expect(model.visibleFocusedChat?.readSessionId == stored)
        #expect(hub.present(reply(stored), isRemote: true).isEmpty)
        #expect(hub.present(reply(other), isRemote: true).contains(.sound))
        ReplyPeek.shared.dismiss(up: true)
        chat.covered = true
        #expect(model.visibleFocusedChat == nil)
        #expect(hub.viewing == nil)
        #expect(hub.viewingStored == nil)
        let result = hub.present(reply(stored), isRemote: true)
        #expect(result.contains([.list, .sound]))
        #expect(result.contains(.banner) == !banners)
        #expect((ReplyPeek.shared.view != nil) == banners)
        #expect(hub.present(reply(other), isRemote: true).contains(.sound))
        chat.covered = false
        #expect(model.visibleFocusedChat?.readSessionId == stored)
        #expect(hub.viewing == "runtime-a")
        #expect(hub.viewingStored == stored)
        #expect(hub.present(reply(stored), isRemote: true).isEmpty)
    }

    @Test func lateOpenWhileCoveredCannotRestoreSuppression() {
        let hub = NotificationHub.shared
        let previous = (hub.viewing, hub.viewingStored)
        defer { (hub.viewing, hub.viewingStored) = previous }
        let model = AppModel()
        let chat = chat(model)
        chat.covered = true
        model.notificationsFocus(runtime: chat.runtimeSessionId, stored: stored)
        #expect(hub.viewing == nil)
        #expect(hub.viewingStored == nil)
    }

    @Test func uncoverWithdrawsOnlyTheReadChat() async {
        let hub = NotificationHub.shared
        let previous = (hub.viewing, hub.viewingStored, hub.deliveredInventory, hub.removeDelivered)
        defer { (hub.viewing, hub.viewingStored, hub.deliveredInventory, hub.removeDelivered) = previous }
        var inventory: [UNNotificationRequest] = []
        var reads = 0
        var removed: [String] = []
        hub.deliveredInventory = { reads += 1; return inventory }
        hub.removeDelivered = { ids in removed += ids; inventory.removeAll { ids.contains($0.identifier) } }
        let model = AppModel()
        let chat = chat(model)
        for _ in 0..<200 where reads == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(reads > 0)
        chat.covered = true
        for session in [stored, other] {
            let content = reply(session)
            content.threadIdentifier = session
            inventory.append(UNNotificationRequest(identifier: session, content: content, trigger: nil))
        }
        model.notificationsReadOnReturn()
        await Task.yield()
        #expect(removed.isEmpty)
        chat.covered = false
        for _ in 0..<200 where removed.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(removed == [stored])
        #expect(inventory.map(\.identifier) == [other])
    }

    @Test func nativeBannersRespectProjectAndGroupRules() {
        let prefs = UserDefaults.standard.object(forKey: NotificationPrefs.bannersKey)
        NotificationPrefs.setBanners(false)
        defer { UserDefaults.standard.set(prefs, forKey: NotificationPrefs.bannersKey) }
        let hub = NotificationHub()
        hub.foreground = { true }
        let projects = ProjectMuteCenter(storage: .init(load: { nil }, save: { _ in }))
        projects.account = { "gateway-a" }
        let content = reply(stored)
        #expect(hub.present(content, isRemote: true, projectMutes: projects) == [.banner, .list, .sound, .badge])
        projects.update([stored: .needsMe])
        #expect(hub.present(content, isRemote: true, projectMutes: projects).isEmpty)
        projects.update([stored: .mute])
        #expect(hub.present(content, isRemote: true, projectMutes: projects).isEmpty)
        projects.update([:])
        hub.isRoomMemberSession = { $0 == stored }
        #expect(hub.present(content, isRemote: true, projectMutes: projects).isEmpty)
        #expect(hub.present(reply(other), isRemote: true, projectMutes: projects).contains(.banner))
        hub.isRoomMemberSession = { _ in false }
        content.body = "(pass)"
        #expect(hub.present(content, isRemote: true, projectMutes: projects).isEmpty)
        content.body = "Please do not (pass) on this demo."
        #expect(hub.present(content, isRemote: true, projectMutes: projects).contains(.banner))
        let invalid = UNMutableNotificationContent()
        #expect(hub.present(invalid, isRemote: true, projectMutes: projects).isEmpty)
        invalid.userInfo = ["seal": ["v": 1, "kid": "missing", "box": "invalid"]]
        #expect(hub.present(invalid, isRemote: true, projectMutes: projects).isEmpty)
    }

    @Test(arguments: [UIModalPresentationStyle.pageSheet, .fullScreen])
    func screensSheetsTabsAndHiddenPanesUpdateReading(style: UIModalPresentationStyle) async throws {
        let hub = NotificationHub.shared
        let previous = (hub.viewing, hub.viewingStored)
        let model = AppModel()
        let live = chat(model)
        let screen = ChatViewController(session: live)
        let navigation = UINavigationController(rootViewController: screen)
        let tabs = UITabBarController()
        tabs.viewControllers = [navigation, UIViewController()]
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = tabs
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
            live.stopObserving()
            (hub.viewing, hub.viewingStored) = previous
        }
        window.layoutIfNeeded()
        try #require(await waitUntil { screen.didAppear && !live.covered })
        screen.refreshReadingVisibility()
        #expect(model.visibleFocusedChat != nil)

        navigation.view.isHidden = true
        screen.refreshReadingVisibility()
        #expect(live.covered)
        #expect(hub.viewingStored == nil)
        navigation.view.isHidden = false
        screen.refreshReadingVisibility()
        #expect(!live.covered)
        #expect(hub.viewingStored == stored)

        tabs.selectedIndex = 1
        screen.refreshReadingVisibility()   // MainTabController's selection hook.
        #expect(await waitUntil { live.covered })
        #expect(hub.viewingStored == nil)
        tabs.selectedIndex = 0
        #expect(await waitUntil { !live.covered })

        navigation.pushViewController(UIViewController(), animated: false)
        #expect(await waitUntil { live.covered })
        #expect(hub.viewingStored == nil)
        navigation.popViewController(animated: false)
        #expect(await waitUntil { !live.covered })

        let sheet = UIViewController()
        sheet.modalPresentationStyle = style
        var presented = false
        screen.present(sheet, animated: false) { presented = true }
        try #require(await waitUntil { presented })
        #expect(await waitUntil { live.covered })
        #expect(model.visibleFocusedChat == nil)
        #expect(hub.viewingStored == nil)
        var dismissed = false
        sheet.dismiss(animated: false) { dismissed = true }
        try #require(await waitUntil { dismissed })
        #expect(await waitUntil { !live.covered })
        #expect(hub.viewingStored == stored)
    }

    @Test func staleCoverCallbackCannotClearAnotherChat() {
        let hub = NotificationHub.shared
        let previous = (hub.viewing, hub.viewingStored)
        defer { (hub.viewing, hub.viewingStored) = previous }
        let model = AppModel()
        let first = chat(model)
        let second = chat(model)
        first.covered = true
        #expect(model.focusedChat === second)
        #expect(hub.viewing == "runtime-a")
        #expect(hub.viewingStored == stored)
    }
}
