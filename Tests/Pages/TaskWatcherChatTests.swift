import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized)
struct TaskWatcherChatTests {
    private var bots: [Bot] {
        ["default", "ivy", "otto"].map {
            Bot(id: $0, name: $0.capitalized, role: nil, preview: nil, lastActive: nil, isWorking: false,
                unread: false, pinned: false, pinOrder: nil, sectionName: nil, hidden: false,
                canonicalSessionId: nil, head: nil)
        }
    }
    private var sections: [TodoUserSection] {
        [TodoUserSection(id: "other", name: "Other", bot: "otto"),
         TodoUserSection(id: "work", name: "Work", bot: "ivy")]
    }
    private func task(_ extra: [String: JSONValue] = [:]) throws -> TodoTask {
        var fields: [String: JSONValue] = ["id": .string("watcher-" + UUID().uuidString), "rev": 1,
            "title": "Draft the release outline", "who": "me", "status": "open", "section": "work",
            "created_by": "otto", "source": ["kind": "chat", "profile": "otto", "session_id": "demo-source"]]
        fields.merge(extra) { _, value in value }
        return try JSONDecoder().decode(TodoTask.self, from: JSONValue.object(fields).encoded())
    }

    @Test func assignedBotWins() throws {
        for who in ["bot", "together"] {
            let t = try task(["who": .string(who), "bot": "otto"])
            #expect(TaskChatLinks.bot(for: t, bots: bots, sections: sections)?.id == "otto")
            #expect(TaskChatLinks.offersChat(for: t, sections: sections))
        }
    }

    @Test func ownerOrMissingAssigneeUsesTheDisplayedWatcher() throws {
        for who in [JSONValue.string("me"), .null] {
            let t = try task(["who": who, "bot": .null])
            #expect(TodoLists.watchedBy(t, sections: sections, botName: { $0 ?? "" }) == "watched by ivy")
            #expect(TaskChatLinks.bot(for: t, bots: bots, sections: sections)?.id == "ivy")
            #expect(TaskChatLinks.offersChat(for: t, sections: sections))
        }
    }

    @Test func noWatcherDoesNotInventAChat() throws {
        let cases: [[String: JSONValue]] = [["section": .null], ["section": "missing"], ["status": "done"]]
        for extra in cases {
            #expect(!TaskChatLinks.offersChat(for: try task(extra), sections: sections))
        }
        #expect(!TaskChatLinks.offersChat(for: try task(), sections: [TodoUserSection(id: "work", name: "Work")]))
        #expect(TaskChatLinks.bot(for: try task(), bots: bots.filter { $0.id != "ivy" }, sections: sections) == nil)
    }

    @Test func openingWatcherChatKeepsTaskContextAndLinksItsCreatedSession() async throws {
        let t = try task()
        let wire = try JSONValue.parse(JSONEncoder().encode(t))
        let lists = try JSONValue.parse(JSONEncoder().encode(sections))
        let client = PagesFakeClient { request in
            if request.method == "GET", request.path == TasksAPI.base {
                return ["rev": 1, "tasks": .array([wire]), "sections": lists, "settings": .object([:])]
            }
            if request.method == "PATCH", var updated = wire.object {
                updated["chat"] = request.body?.object?["chat"]
                updated["rev"] = 2
                return .object(updated)
            }
            return .object([:])
        }
        let store = TasksStore(api: TasksAPI(client: client), account: client.account, directory: nil)
        await store.refresh()
        let pages = WatcherPages(client: client, bots: bots)
        let context = MorePages.Context(services: FakeAppServices(), pages: pages, client: client,
                                       account: client.account, makeChat: { ChatViewController(session: $0) })
        defer { TaskChatLinks.clear(task: t.id, account: client.account) }
        // Both the embedded page (phone, iPad and Mac Tasks window) and the Mac inspector use the same watcher.
        let embedded = TodoSheet.page(taskID: t.id, store: store, context: context, beside: false)
        #expect(embedded is ChatViewController)
        #expect(TodoSheet.model(of: embedded)?.chat?.session.profile == "ivy")
        let beside = TodoSheet.page(taskID: t.id, store: store, context: context, beside: true)
        #expect(TodoSheet.model(of: beside)?.split == true)
        #expect(TodoSheet.model(of: beside)?.keptChat?.session.profile == "ivy")
        let model = try #require(TaskPage.chatModel(t, store: store, context: context) as? LiveChatSession)
        #expect(model.profile == "ivy")
        #expect(pages.createdTitle == TaskChatLinks.sessionTitle(t))
        #expect(model.pendingScope == "task." + t.id)
        #expect(TaskChatLinks.link(t, account: client.account) == nil, "Opening does not create an empty chat")
        let outgoing = try #require(model.wrapsSend?("What should I do next?"))
        #expect(outgoing.display == "What should I do next?")
        #expect(outgoing.text.contains(t.id) && outgoing.text.contains(t.title))

        let created = try #require(pages.created)
        created("demo-watcher-session")
        // The store publishes its optimistic chat before its asynchronous PATCH reaches the client.
        for _ in 0..<100 where TaskChatLinks.unsaved(t, account: client.account) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!TaskChatLinks.unsaved(t, account: client.account))
        let linked = try #require(store.task(t.id))
        #expect(linked.chat == TodoChat(profile: "ivy", sessionId: "demo-watcher-session"))
        #expect(client.log.contains { $0.method == "PATCH" && $0.path == TasksAPI.base + "/" + t.id
            && $0.body?.object?["chat"] == TodoChat(profile: "ivy", sessionId: "demo-watcher-session").json })
        #expect(TaskChatLinks.link(linked, account: client.account)?.sessionId == "demo-watcher-session")
        _ = TaskPage.chatModel(linked, store: store, context: context)
        #expect(pages.reopened?.profile == "ivy" && pages.reopened?.id == "demo-watcher-session")
    }
}

@MainActor private final class WatcherPages: PagesServices {
    let client: PagesFakeClient
    let bots: [Bot]
    var created: (@MainActor (String) -> Void)?
    var createdTitle: String?
    var reopened: SessionSummary?
    var account: GatewayAccount? { client.account }
    var gateway: (any GatewayClient)? { client }
    var readOnlyGateway: Bool { false }
    var onSignOutPages: (() -> Void)?
    init(client: PagesFakeClient, bots: [Bot]) { self.client = client; self.bots = bots }
    func chat(for session: SessionSummary) -> ChatSessionModel {
        reopened = session
        return UnavailableChat(title: session.title, profile: session.profile, head: nil)
    }
    func taskChat(for bot: Bot, sessionTitle: String, shownTitle: String,
                  created: @escaping @MainActor (String) -> Void) -> ChatSessionModel {
        self.created = created
        createdTitle = sessionTitle
        let live = LiveChatSession(client: client, account: client.account, profile: bot.id, storedSessionId: nil,
                                   title: shownTitle, head: nil, cache: makeTempCache(), resolveSessionId: nil,
                                   startsNew: true, frameMode: .manual)
        live.opensOnFirstSend = true
        return live
    }
}
