import Foundation
import Testing
import UIKit
@testable import HermesHQNative

/// [usage-limits] #1243: Usage & Limits as a sidebar place (the Mac's Tools, Add to Sidebar, Settings › Tabs): a place
/// like any other for the lists, which opens a sheet instead of being selected. Never on OpenClaw.
@Suite struct UsageLimitsPlaceTests {
    private let limits = TabChoice.page(CommandCenterNames.limitsPageID)
    private let files = TabChoice.page("files")

    private func defaults() -> UserDefaults {
        let name = "UsageLimitsPlaceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func isAPlaceWithATagOfItsOwnAfterEveryOlderPage() {
        #expect(TabChoice.pageIDs.last == CommandCenterNames.limitsPageID)
        #expect(limits.tag == TabChoice.page(PluginCatalogEntry.gbrainRowID).tag + 1)
        #expect(TabChoice(tag: limits.tag) == limits)
        #expect(TabChoice(key: limits.key) == limits)
        // Older places keep their tags.
        #expect(files.tag == 100 && TabChoice.page("usage").tag == TabChoice.page("passwords").tag - 1)
        #expect(!TabOrder.defaultTabs.contains(limits))   // a Tool until the user places it
    }

    @Test func isPlacedMovedAndRemovedLikeAnyPlace() {
        let defaults = defaults()
        let sessions = SidebarEntry.place(.main(.sessions))
        let entry = SidebarEntry.place(limits)
        let all: (SidebarEntry) -> Bool = { _ in true }
        var layout = SidebarLayout.adding(limits, to: [sessions, .place(files)])
        #expect(layout == [sessions, .place(files), entry])
        layout = SidebarLayout.moving(entry, by: -1, in: layout, shown: all)
        #expect(layout == [sessions, entry, .place(files)])
        #expect(SidebarLayout.set(layout, in: defaults))
        #expect(SidebarLayout.entries(in: defaults) == layout)
        #expect(TabOrder.tabs(in: defaults) == [.main(.sessions), limits, files])
        #expect(SidebarLayout.removing(entry, from: layout) == [sessions, .place(files)])
        // Hidden again: Tools have it back.
        #expect(!SidebarLayout.removing(entry, from: layout).contains(entry))
    }

    @Test func isLeftOutOnOpenClaw() {
        let tabs: [TabChoice] = [.main(.sessions), limits, files]
        #expect(TabOrder.displayed(tabs, openClaw: true) == [.main(.sessions), files])
        #expect(TabOrder.displayed(tabs, openClaw: false) == tabs)
        let layout: [SidebarEntry] = [.place(.main(.sessions)), .place(limits), .separator(0), .place(files)]
        #expect(SidebarLayout.displayed(layout, openClaw: true) == [.place(.main(.sessions)), .separator(0), .place(files)])
        #expect(SidebarLayout.displayed(layout, openClaw: false) == layout)
        #expect(TabOrder.openClawChoice(limits, hasChats: true) == nil)
    }

    @MainActor @Test func theRowIsASheetNotAPageAndItsPlaceOpensItOnce() throws {
        var opened: [UIView?] = []
        let anchor = UIView()
        var row = MoreRow(id: CommandCenterNames.limitsPageID, title: CommandCenterNames.limits, symbol: "gauge.with.dots.needle.33percent",
                          image: nil, tile: .orange) { nil }
        row.action = { opened.append($0) }
        #if targetEnvironment(macCatalyst)
        let place = try #require(PagesTabs.pageTab(row, openClaw: false) as? SheetPlaceController)
        #expect(place.tabBarItem.tag == limits.tag)
        #expect(place.tabBarItem.accessibilityIdentifier == "tab-page-usage-limits")
        #expect(place.tabBarItem.title == CommandCenterNames.limits)
        #expect(opened.isEmpty)   // making the place opens nothing
        #expect(SheetPlaceController.run(place, anchor: anchor))
        #expect(opened.count == 1 && opened.first.flatMap { $0 } === anchor)
        // A page's place is not a sheet: nothing to run, nothing opened.
        let page = PagesTabs.pageTab(MoreRow(id: "files", title: "Files", symbol: nil, image: nil, tile: .blue) { UIViewController() }, openClaw: false)
        #expect(page != nil && !SheetPlaceController.run(page))
        #expect(opened.count == 1)
        #else
        // The iPhone's and iPad's bar has no tab that opens a sheet: the row stays in More.
        #expect(PagesTabs.pageTab(row, openClaw: false) == nil)
        #expect(opened.isEmpty)
        #endif
    }

    #if targetEnvironment(macCatalyst)
    @MainActor @Test func aPickedSheetPlaceIsNeverSelected() throws {
        var opened = 0
        let place = SheetPlaceController(rootViewController: UIViewController())
        place.open = { _ in opened += 1 }
        let root = UITabBarController()
        let other = UINavigationController(rootViewController: UIViewController())
        root.setViewControllers([other, place], animated: false)
        root.selectedIndex = 0
        // `RootSplitController.switchPlace` and `MainTabController.pick`/`show` ask `run` first: one sheet, no switch.
        #expect(SheetPlaceController.run(place))
        #expect(opened == 1 && root.selectedViewController === other)
        #expect(!SheetPlaceController.run(other) && !SheetPlaceController.run(nil))
    }
    #endif
}
