import Foundation
import Testing
import UIKit
@testable import HermesHQNative

/// Today's "N more in <list>" row is the last row of its group's card, not a bare row under it.
@MainActor
struct TasksMoreRowCardTests {
    #if !targetEnvironment(macCatalyst)
    private final class Pages: PagesServices {
        let client: PagesFakeClient
        init(_ client: PagesFakeClient) { self.client = client }
        var account: GatewayAccount? { client.account }
        var gateway: (any GatewayClient)? { client }
        var bots: [Bot] { [] }
        var readOnlyGateway: Bool { false }
        func chat(for session: SessionSummary) -> ChatSessionModel { fatalError("not opened here") }
        var onSignOutPages: (() -> Void)?
    }

    private func list(in view: UIView) -> UICollectionView? {
        if let found = view as? UICollectionView { return found }
        return view.subviews.lazy.compactMap { self.list(in: $0) }.first
    }

    @Test func moreRowStandsOnTheSameCardAsItsTasks() async throws {
        let tasks = (1...5).map { index in
            JSONValue.object(["id": .string("t\(index)"), "rev": 1, "title": .string("Demo task \(index)"), "who": "me",
                              "status": "open", "section": "work", "priority": 0, "notes": "", "position": .number(Double(index)),
                              "created_at": "2026-11-10T08:00:00Z", "updated_at": "2026-11-10T08:00:00Z", "steps": .array([])])
        }
        let client = PagesFakeClient { _ in
            .object(["rev": 1, "tasks": .array(tasks), "goals": .array([]),
                     "sections": .array([.object(["id": "work", "name": "Work"])])])
        }
        let store = TasksStore(api: TasksAPI(client: client), account: client.account, directory: nil)
        let context = MorePages.Context(services: FakeAppServices(), pages: Pages(client), client: client,
                                        account: client.account, makeChat: { _ in UIViewController() })
        let controller = TasksViewController(store: store, context: context, pinnedView: .today)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        await store.refresh(force: true)
        controller.show(.today)

        var found: (task: UICollectionViewListCell, more: UICollectionViewListCell)?
        for _ in 0..<40 where found == nil {
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()
            guard let collection = list(in: controller.view) else { continue }
            let task = collection.visibleCells.first { $0.accessibilityIdentifier == "task-row-Demo task 3" }
            if let task, let path = collection.indexPath(for: task),
               let more = collection.cellForItem(at: IndexPath(item: path.item + 1, section: path.section)),
               let task = task as? UICollectionViewListCell, let more = more as? UICollectionViewListCell {
                found = (task, more)
            }
        }
        let (task, more) = try #require(found, "Today shows three of the list, then the more row")

        func fill(_ cell: UICollectionViewListCell, pressed: Bool) async throws -> UIColor {
            cell.isHighlighted = pressed
            cell.setNeedsUpdateConfiguration()
            try await Task.sleep(for: .milliseconds(100))
            let background = try #require(cell.backgroundConfiguration).updated(for: cell.configurationState)
            return background.resolvedBackgroundColor(for: cell.tintColor).resolvedColor(with: cell.traitCollection)
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            let resting = try await fill(more, pressed: false)
            let taskResting = try await fill(task, pressed: false)
            #expect(resting == taskResting, "\(style.rawValue): \(resting) / \(taskResting)")
            #expect(resting.cgColor.alpha > 0)
            let pressed = try await fill(more, pressed: true)
            _ = try await fill(more, pressed: false)
            let taskPressed = try await fill(task, pressed: true)
            _ = try await fill(task, pressed: false)
            // A press reads as on any task of the card (UIKit's own; in Light its colour is not in the configuration).
            #expect(pressed == taskPressed, "\(style.rawValue): \(pressed) / \(taskPressed)")
            if style == .dark { #expect(pressed != resting) }
        }
    }
    #endif
}
