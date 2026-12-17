import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized)
struct PreviewSuggestionSettingTests {
    private func bar(in view: UIView) -> PreviewSuggestionBar? {
        if let bar = view as? PreviewSuggestionBar { return bar }
        return view.subviews.lazy.compactMap { bar(in: $0) }.first
    }

    @Test func defaultOnOffDropsCandidatesAndRestoresNewSuggestions() async throws {
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: PreviewSuggestionsPreference.key)
        defer { defaults.set(before, forKey: PreviewSuggestionsPreference.key) }
        defaults.removeObject(forKey: PreviewSuggestionsPreference.key)
        #expect(PreviewSuggestionsPreference.isEnabled)
        let session = PreviewSettingSession()
        let chat = ChatViewController(session: session)
        var opened: String?
        chat.onOpenPreviewSuggestion = { opened = $0 }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = UINavigationController(rootViewController: chat)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        chat.loadViewIfNeeded()
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let visible = try #require(bar(in: chat.view))
        #expect(visible.items == [.web("http://localhost:3000/")])
        let stack = try #require(visible.superview as? UIStackView)
        let onHeight = stack.bounds.height
        #expect(onHeight > 0)
        try screenshot(window, name: "chat-on")
        let reads = session.detailReads

        PreviewSuggestionsPreference.isEnabled = false
        window.layoutIfNeeded()
        #expect(bar(in: chat.view) == nil)
        #expect(!stack.arrangedSubviews.contains(visible))
        #expect(stack.isHidden || stack.bounds.height < onHeight)
        #expect(session.detailReads == reads)
        try screenshot(window, name: "chat-off")

        session.target = "http://localhost:3000/new"
        session.onChange?(.reset)
        try await Task.sleep(for: .milliseconds(100))
        #expect(bar(in: chat.view) == nil)
        #expect(session.detailReads == reads, "Disabled suggestions must not even collect tool details")
        PreviewSuggestionsPreference.isEnabled = true
        window.layoutIfNeeded()
        #expect(bar(in: chat.view)?.items == [.web("http://localhost:3000/new")])
        #expect(opened == nil, "Neither toggling nor recomputing opens a preview")
    }

    @Test func startsDisabledAndOnlyCollectsAfterEnabling() {
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: PreviewSuggestionsPreference.key)
        defer { defaults.set(before, forKey: PreviewSuggestionsPreference.key) }
        PreviewSuggestionsPreference.isEnabled = false
        let session = PreviewSettingSession()
        let chat = ChatViewController(session: session)
        chat.onOpenPreviewSuggestion = { _ in }
        chat.loadViewIfNeeded()
        #expect(bar(in: chat.view) == nil)
        #expect(session.detailReads == 0)
        PreviewSuggestionsPreference.isEnabled = true
        #expect(bar(in: chat.view)?.items.count == 1)
    }

    @Test func settingsRowCanBeRevealed() async throws {
        let root = SettingsRootController(services: FakeAppServices())
        let navigation = UINavigationController(rootViewController: root)
        root.router.navigation = navigation
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        root.loadViewIfNeeded()
        #if targetEnvironment(macCatalyst)
        navigation.pushViewController(ChatSettingsPage.make(model: root.model, router: root.router,
            actions: SettingsFileActions(router: root.router), reveal: ChatSettingsRows.suggestPreviews), animated: false)
        #else
        root.open(target: .root(ChatSettingsRows.suggestPreviews))
        #endif
        try await Task.sleep(for: .seconds(2))
        window.layoutIfNeeded()
        try screenshot(window, name: "settings")
        #expect(navigation.topViewController?.title == "Chat")
    }

    private func screenshot(_ window: UIWindow, name: String) throws {
        let folder = URL(fileURLWithPath: "/tmp/q-preview-setting-evidence", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if targetEnvironment(macCatalyst)
        let device = "mac"
        #else
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        #endif
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        try image.pngData()?.write(to: folder.appendingPathComponent("\(device)-\(name).png"))
    }
}

@MainActor private final class PreviewSettingSession: ChatSessionModel, ChatToolDetails {
    let title = "Otto"
    let profile = "otto"
    let head: JSONValue? = nil
    var messages = [ChatMessage(id: "sample", role: .assistant, parts: [
        .text("The sample page is ready at http://localhost:3000/."),
        .tool(ToolCall(id: "preview", name: "terminal", title: "Start sample page", argsText: nil,
                       summary: nil, state: .done, durationSeconds: nil)),
    ])]
    var target = "http://localhost:3000/"
    var detailReads = 0
    var isRunning = false
    var hasOlder = false
    var isLoadingOlder = false
    var connection: ConnectionState = .ready
    var statusText: String? = nil
    var onChange: ((ChatChange) -> Void)?
    func start() {}
    func stopObserving() {}
    func loadOlder() {}
    func send(_ text: String) {}
    func stop() {}
    func toolDetail(messageId: String, toolId: String) -> ToolDetail? {
        detailReads += 1
        return ToolPresentation.detail(args: [:], argsText: nil, result: ["url": .string(target)],
                                       isError: false, inlineDiff: nil, payloadRef: nil, toolName: "terminal")
    }
}
