// A chat opened from a search result starts at the message its excerpt came from. Fictional stand-ins only.
import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct SearchLandingTests {
    private static func text(_ index: Int) -> String {
        switch index {
        case 10: "Our league has **four teams** this spring."
        case 50: "Other teams can join in autumn."
        default: "Filler message \(index).\nA second line.\nA third line."
        }
    }

    private static let messages = (0..<60).map { index in
        ChatMessage(id: "m\(index)", role: index.isMultiple(of: 2) ? .user : .assistant, parts: [.text(text(index))],
                    timestamp: Date(timeIntervalSince1970: 1_791_000_000 + Double(index)), rowId: index + 1)
    }
    private static let snippet = "...has **four >>>teams<<< this..."

    private func window(_ root: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: root)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func shows(_ row: String, _ chat: ChatViewController) -> Bool {
        chat.tableViewForTests.visibleCells.contains { ($0 as? ChatBubbleCell)?.rowId == row }
    }

    // MARK: Which message

    @Test func theExcerptPicksItsMessageOverANewerUseOfTheWord() throws {
        let landing = try #require(SearchLanding(snippet: Self.snippet, query: "teams"))
        #expect(landing.term == "teams")
        #expect(landing.match(in: Self.messages) == ChatFindMatch(rowId: "m10|b0", messageId: "m10", occurrence: 0))
        #expect(landing.match(in: Array(Self.messages.suffix(30))) == nil, "a newer use of the word is not the match")
    }

    @Test func anExcerptInALaterPartOfAReplyPicksThatPart() throws {
        let reply = ChatMessage(id: "a", role: .assistant, parts: [.text("Counting teams."), .text("There are four teams this spring.")],
                                timestamp: nil, rowId: nil)
        let landing = try #require(SearchLanding(snippet: "four >>>teams<<< this", query: "teams"))
        #expect(landing.match(in: [reply])?.rowId == "a|b1")
    }

    // MARK: On screen

    @Test func tappingAMessageResultOpensTheChatAtTheMatch() async throws {
        let client = BotsFakeGatewayClient()
        let snippet = Self.snippet
        client.onREST { _, path, _, _ in
            if path == "/api/sessions/search" {
                return try (["results": [["session_id": "league", "title": "Spring league", "snippet": .string(snippet)]]] as JSONValue).encoded()
            }
            if path == "/api/profiles/sessions/sidebar" {
                let row: JSONValue = ["id": "other", "profile": "ivy", "title": "Groceries", "last_active": 1_791_000_000, "source": "desktop"]
                return try (["recents": ["sessions": .array([row])], "cron": ["sessions": []], "messaging": ["sessions": []]] as JSONValue).encoded()
            }
            return try (["ok": true] as JSONValue).encoded()
        }
        let store = SessionStore(client: client, account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: .fast)
        defer { store.stop() }
        #expect(await BotsTest.waitUntil { store.loadState == .ready })
        let services = Services(store: store, messages: Self.messages)
        let list = SessionsViewController(services: services) { ChatViewController(session: $0) }
        let window = try window(list)
        defer { window.isHidden = true; window.rootViewController = nil }
        list.search("teams")
        let found = { list.paneOrder.first { $0.hasSuffix("league") } }
        #expect(await BotsTest.waitUntil(.seconds(5)) { found() != nil })
        list.open(try #require(found()))
        let chat = try #require(list.navigationController?.topViewController as? ChatViewController)
        #expect(await BotsTest.waitUntil(.seconds(10)) { chat.findController?.current == 0 && shows("m10|b0", chat) })
        #expect(!chat.isAtBottomForTests)
        #expect(chat.findController?.bar.field.isFirstResponder == false, "the keyboard stays down")
    }

    @Test func aMatchThatLoadsAfterTheChatOpensIsShownThen() async throws {
        let session = SpyChatSession()
        session.messages = Array(Self.messages.suffix(30))
        session.hasOlder = true
        let chat = ChatViewController(session: session)
        chat.searchLanding = SearchLanding(snippet: Self.snippet, query: "teams")
        let window = try window(chat)
        defer { window.isHidden = true; window.rootViewController = nil }
        #expect(await BotsTest.waitUntil(.seconds(5)) { chat.didAppear })
        try await Task.sleep(for: .milliseconds(300))
        #expect(chat.findController == nil && chat.isAtBottomForTests, "not loaded: the chat opens as it always has")
        session.messages = Self.messages
        session.onChange?(.prependedOlder(count: 30))
        #expect(await BotsTest.waitUntil(.seconds(10)) { chat.findController?.current == 0 && shows("m10|b0", chat) })
    }

    @Test func scrollingFirstKeepsTheReadersPlace() async throws {
        let session = SpyChatSession()
        session.messages = Array(Self.messages.suffix(30))
        let chat = ChatViewController(session: session)
        chat.searchLanding = SearchLanding(snippet: Self.snippet, query: "teams")
        let window = try window(chat)
        defer { window.isHidden = true; window.rootViewController = nil }
        #expect(await BotsTest.waitUntil(.seconds(5)) { chat.didAppear })
        chat.scrollViewWillBeginDragging(chat.tableViewForTests)
        session.messages = Self.messages
        session.onChange?(.prependedOlder(count: 30))
        try await Task.sleep(for: .milliseconds(500))
        #expect(chat.findController == nil)
    }
}

@MainActor private final class Services: AppServices, SessionsServices {
    let sessionStore: SessionStore?
    private let messages: [ChatMessage]
    var account: GatewayAccount? = .botsTestAccount
    var bots: [Bot] = []
    var sessions: [SessionSummary] = []
    var connection: ConnectionState = .ready
    var onBotsChange: (() -> Void)?
    var onSessionsChange: (() -> Void)?
    var onConnectionChange: (() -> Void)?

    init(store: SessionStore, messages: [ChatMessage]) {
        sessionStore = store
        self.messages = messages
    }

    func refreshBots() {}
    func refreshSessions() {}
    func chat(for bot: Bot) -> ChatSessionModel { chat() }
    func chat(for session: SessionSummary) -> ChatSessionModel { chat() }
    func markRead(_ bot: Bot) {}
    func signOut() {}

    private func chat() -> ChatSessionModel {
        let session = SpyChatSession()
        session.messages = messages
        return session
    }
}
