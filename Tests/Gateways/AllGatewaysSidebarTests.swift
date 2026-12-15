#if DEBUG && targetEnvironment(macCatalyst)
// [all-gateways] Phase 1a (spec 3x-all-gateways §5): opening a chat on another gateway makes the tab controller set its
// places again (`MainTabController.refreshToolTabsForFocusedGateway`). The Mac sidebar must not be made again for
// that, nor glide its bots while the focus settles; it is made again only when the places look different.

import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite(.serialized)
struct AllGatewaysSidebarTests {
    // MARK: A place's gateway selector (phase 1c on the Mac)

    @Test func aPlacesSelectorStandsAfterThePagesOwnLeadingItems() {
        let page = UIViewController()
        MacPlaceTitle.mark(page)
        let own = UIBarButtonItem(title: "View", style: .plain, target: nil, action: nil)
        page.navigationItem.leftBarButtonItems = [own]
        let line = UIButton()
        MacPlaceTitle.setSelector(line, for: page)
        #expect(page.navigationItem.leftBarButtonItems?.count == 2)
        #expect(page.navigationItem.leftBarButtonItems?.last?.customView === line)
        // The page sets its items again (Tasks does as its view changes, also to none): the selector is back at once.
        page.navigationItem.leftBarButtonItems = [own]
        #expect(page.navigationItem.leftBarButtonItems?.count == 2)
        #expect(page.navigationItem.leftBarButtonItems?.last?.customView === line)
        page.navigationItem.leftBarButtonItems = nil
        #expect(page.navigationItem.leftBarButtonItems?.count == 1)
        #expect(page.navigationItem.leftBarButtonItems?.last?.customView === line)
        page.navigationItem.leftBarButtonItem = own
        #expect(page.navigationItem.leftBarButtonItems?.last?.customView === line)
        // The bar's check as it lays out finds it standing: once.
        MacPlaceTitle.placeSelector(in: page.navigationItem)
        #expect(page.navigationItem.leftBarButtonItems?.count == 2)
        // One gateway mode: gone.
        MacPlaceTitle.setSelector(nil, for: page)
        #expect(page.navigationItem.leftBarButtonItems?.count == 1)
        #expect(MacPlaceTitle.selector(for: page) == nil)
    }

    @Test func aPlacesTitleLeadsBeforeItsSelector() {
        let page = UIViewController()
        page.title = "Tasks"
        MacPlaceTitle.mark(page)
        MacPlaceTitle.setSelector(UIButton(), for: page)
        MacPlaceTitle.leadIfMarked(page)
        let items = page.navigationItem.leftBarButtonItems ?? []
        #expect(items.count == 2, "the title, then the selector")
        #expect(!(items.first is MacPlaceTitle.SelectorItem))
        #expect(items.last is MacPlaceTitle.SelectorItem)
    }

    @Test func anInlineTitleDrawsTheSelectorUnderItself() {
        let page = UIViewController()
        page.navigationItem.largeTitleDisplayMode = .inline
        MacPlaceTitle.mark(page)
        let line = UIButton()
        MacPlaceTitle.setSelector(line, for: page)
        #expect(page.navigationItem.largeSubtitleView === line)
        #expect(page.navigationItem.leftBarButtonItems?.isEmpty ?? true)
        MacPlaceTitle.setSelector(nil, for: page)
        #expect(page.navigationItem.largeSubtitleView == nil)
    }

    @Test func aGatewayFocusSetsThePlacesAgainWithoutRebuildingTheSidebar() {
        let tabs = MainTabController(services: FakeAppServices()) { _ in UIViewController() }
        let sidebar = MacSidebar(tabs: tabs)
        sidebar.rebuild()
        let before = tabs.placedTabs.map { ObjectIdentifier($0) }
        let rebuilds = MacSidebar.debugRebuilds

        // The focus hop's own path: new page controllers, the same places.
        tabs.refreshToolTabsForFocusedGateway()
        sidebar.placesChanged()
        #expect(MacSidebar.debugRebuilds == rebuilds, "the same places: the rows stay, pointed at their new controllers")
        sidebar.placesChanged()
        #expect(MacSidebar.debugRebuilds == rebuilds)
        #expect(tabs.placedTabs.count == before.count)
    }

    @Test func placesThatLookDifferentStillRebuildTheSidebar() {
        let tabs = MainTabController(services: FakeAppServices()) { _ in UIViewController() }
        let sidebar = MacSidebar(tabs: tabs)
        sidebar.rebuild()
        let rebuilds = MacSidebar.debugRebuilds
        guard let first = tabs.placedTabs.first else {
            Issue.record("the tab controller placed nothing")
            return
        }
        let title = first.tabBarItem.title
        defer { first.tabBarItem.title = title }
        first.tabBarItem.title = (title ?? "") + " renamed"
        sidebar.placesChanged()
        #expect(MacSidebar.debugRebuilds == rebuilds + 1, "a place named differently is drawn again")
    }

    @Test func aGatewayFocusHoldsTheBotsGlideAndDoesntRebuild() {
        let tabs = MainTabController(services: FakeAppServices()) { _ in UIViewController() }
        let sidebar = MacSidebar(tabs: tabs)
        sidebar.rebuild()
        let rebuilds = MacSidebar.debugRebuilds
        #expect(!sidebar.glidesHeldForFocus)
        sidebar.gatewayFocusChanged()
        #expect(sidebar.glidesHeldForFocus, "the new gateway's rows arrive without a glide")
        #expect(MacSidebar.debugRebuilds == rebuilds)
    }
}
#endif
