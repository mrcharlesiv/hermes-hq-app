import Foundation
import Testing
import UIKit
@testable import HermesHQNative

/// Settings › Chat › Start New Chats In: what the New Chat screen of Sessions selects for each Bot.
@MainActor @Suite("Start New Chats In") struct NewChatStartTests {
    private let store: SessionStore
    private let defaults: UserDefaults

    init() {
        store = SessionStore(client: BotsFakeGatewayClient(), account: .botsTestAccount,
                             cacheDirectory: BotsTest.tempDirectory(), timing: .fast, autoStart: false)
        defaults = UserDefaults(suiteName: "new-chat-start-\(UUID().uuidString)")!
        store.projectsByProfile["ivy"] = [project("site-i", "Site", "/work/site")]
        store.projectsByProfile["otto"] = [project("site-o", "Site", "/work/site"), project("ledger", "Ledger", "/work/ledger")]
    }

    private func project(_ id: String, _ label: String, _ root: String) -> SessionProject {
        SessionProject(id: id, label: label, root: root, paths: [root])
    }
    private func use(_ bot: String, _ project: String?) {
        NewChatLast.note(bot: bot, project: project, account: store.account.id, defaults: defaults)
    }
    private func place(_ bot: String) -> NewChatStart.Place { NewChatStart.place(for: bot, store: store, defaults: defaults) }
    private func turnOn() { defaults.set(NewChatStart.lastUsed, forKey: NewChatStart.key) }

    @Test func noProjectIsTheDefault() {
        use("otto", "/work/ledger")
        #expect(!NewChatStart.usesLast(defaults))
        #expect(place("otto") == .asUsual)
        defaults.set("something newer", forKey: NewChatStart.key)
        #expect(place("otto") == .asUsual, "a word this version does not know")
    }

    @Test func eachBotHasItsOwnLastProject() {
        turnOn()
        use("otto", "/work/ledger")
        use("ivy", "/work/site")
        #expect(place("otto") == .project("/work/ledger"))
        #expect(place("ivy") == .project("/work/site"))
        #expect(place("wren") == .asUsual, "never started from New Chat")
        use("otto", nil)
        #expect(place("otto") == .noProject)
    }

    @Test func anotherGatewaysChoiceIsNotUsed() {
        turnOn()
        NewChatLast.note(bot: "otto", project: "/work/ledger", account: "another-gateway", defaults: defaults)
        #expect(place("otto") == .asUsual)
    }

    @Test func aDeletedOrArchivedProjectIsLeftOut() {
        turnOn()
        use("otto", "/work/ledger")
        store.device.archivedProjects = ["/work/ledger"]
        #expect(place("otto") == .asUsual)
        store.device.archivedProjects = []
        #expect(place("otto") == .project("/work/ledger"))
        store.projectsByProfile["otto"] = [project("site-o", "Site", "/work/site")]
        #expect(place("otto") == .asUsual)
    }

    @Test func projectsNotReadYetAreWaitedFor() {
        turnOn()
        use("otto", "/work/ledger")
        store.projectsByProfile["otto"] = nil
        #expect(place("otto") == .unread)
    }

    @Test func theWayBackToNoProjectStandsBesideASelectedOne() throws {
        #expect(SessionDraft.projectRow("Ledger", leave: nil) {} is UIButton)
        var left = 0, chose = 0
        let row = try #require(SessionDraft.projectRow("Ledger", leave: { left += 1 }) { chose += 1 } as? UIStackView)
        let buttons = row.arrangedSubviews.compactMap { $0 as? UIButton }
        #expect(buttons.map(\.accessibilityIdentifier) == ["chat.start.project", "chat.start.project.none"])
        buttons[1].sendActions(for: .touchUpInside)
        #expect(left == 1 && chose == 0)
        let size = row.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        #expect(size.height >= 44)
    }

    @Test func anUnsentMessageFollowsToNoProjectAndNeverReplacesAnother() {
        let client = BotsFakeGatewayClient()
        let account = GatewayAccount(id: "new-chat-start-\(UUID().uuidString)", baseURL: URL(string: "http://127.0.0.1:9729")!,
                                     kind: .password, username: "tester", label: "fixture")
        let center = AttachmentCenter(account: account, client: client)
        let ledger = "\(account.id)|otto|new|/work/ledger", plain = NewChatStart.plainScope("otto", account: account.id)
        #expect(!NewChatStart.hasPlainDraft("otto", in: center))
        center.setText("Check the totals", scope: ledger, profile: "otto")
        #expect(NewChatStart.takeDraftAlong("otto", from: ledger, in: center))
        #expect(center.draft(plain).text == "Check the totals")
        #expect(center.draft(ledger).text.isEmpty)
        #expect(NewChatStart.hasPlainDraft("otto", in: center))
        center.setText("Another one", scope: ledger, profile: "otto")
        #expect(!NewChatStart.takeDraftAlong("otto", from: ledger, in: center))
        #expect(center.draft(plain).text == "Check the totals" && center.draft(ledger).text == "Another one")
    }

    @Test func settingsSearchFindsTheRow() {
        // `index` is what the search on this device offers. It leaves the Mac's ⌘N rows out, by the start of their id.
        let found = SettingsSearch.results("last project", in: SettingsSearch.index())
        #expect(found.contains { $0.target == .root(ChatSettingsRows.newChatStart) })
        #expect(ChatSettingsRows.contains(ChatSettingsRows.newChatStart))
    }
}
