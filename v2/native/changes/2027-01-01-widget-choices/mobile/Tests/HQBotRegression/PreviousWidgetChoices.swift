import AppIntents
import Foundation
import Testing
@testable import HermesHQNative

extension TileWidgetStoreTests {
    @Test func previousChoicesResolveAfterRenamingAndReordering() async throws {
        let prefix = WidgetVault.testPrefix
        WidgetVault.testPrefix = "widget-choices-test-\(UUID().uuidString)."
        defer {
            TileWidgetStore.removeAll()
            TasksWidgetStore.removeAll()
            WidgetVault.testPrefix = prefix
        }
        // Persisted identifiers from the previous index format, not regenerated from the new choices.
        let savedTile = "d09fb5bad1f446ec", savedList = "list:errands"
        let pin = "ivy\u{1F}/demo/agenda.html"
        let tile = TileWidgetIndex.Tile(id: TileWidgetIndex.key(pin), pin: pin, name: "Renamed", bot: "Ivy",
                                       profile: "ivy", page: "work", pageName: "Work", order: 1)
        var first = tile
        first.pin = "another"
        first.id = TileWidgetIndex.key(first.pin)
        first.order = 0
        let account = TileWidgetIndex.key("demo")
        try #require(TileWidgetStore.saveIndex(.init(state: .live, scheme: "hermes", account: account,
                                                    tint: 0, tintDark: 0, tiles: [first, tile])))
        try #require(TasksWidgetStore.saveIndex(.init(state: .live, scheme: "hermes", account: account,
            views: [.init(id: "today", name: "Today"), .init(id: "list:errands", name: "Shopping")])))
        let tiles = try await TileEntityQuery().entities(for: [savedTile, "removed"])
        let views = try await TasksViewEntityQuery().entities(for: [savedList, "list:removed"])
        #expect(tiles.map(\.id) == [savedTile])
        #expect(views.map(\.id) == [savedList])
        #expect(TileWidgetIntent(tile: tiles.first).tile?.name == "Renamed")
        #expect(TasksWidgetIntent(view: views.first).view?.name == "Shopping")
    }
}
