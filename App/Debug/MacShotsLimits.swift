// [usage-limits] DEBUG: `-HQDebugMacShotsLimits YES` (#1243): Favorites with a Limits tile at every size, then Usage &
// Limits as a Tool in the sidebar (open, folded, the folded Tools menu drawn from its items), and as a place the person
// added (the folded rail's row with its tooltip). The Limits tiles read the stand-in gateway the app is signed in to.
// Pictures: `<name>-favorites.png`, `<name>-tools-open.png`, `<name>-tools-folded.png`, `<name>-tools-folded-menu.png`,
// `<name>-tools-placed-folded.png`, `<name>-tools-picker.png`, and `<name>-limits.txt` (tile frames in the window's
// points, row tooltips, what a pick did). The saved tiles and tab layout are put back at the end.

#if DEBUG && targetEnvironment(macCatalyst)
import UIKit

extension MacShots {
    @MainActor static func limitsTour(_ window: UIWindow, tabs: MainTabController, name: String, folder: URL) async {
        guard let split = tabs.split else { return }
        let bar = split.macSidebar
        var log = ""
        func shot(_ label: String, wait: Double = 1.4) async {
            try? await Task.sleep(for: .seconds(wait))
            shoot(window, to: folder.appending(path: "\(name)-\(label).png"))
        }
        func write() {
            let file = folder.appending(path: "\(name)-limits.txt")
            try? log.write(to: file, atomically: true, encoding: .utf8)
            post(file)
        }
        func descendants(_ view: UIView, where match: (UIView) -> Bool) -> [UIView] {
            (match(view) ? [view] : []) + view.subviews.flatMap { descendants($0, where: match) }
        }

        // The same invented plan the stand-in's `limits.py` reports (profile "realistic"), put in the catalog cache the
        // Limits tile reads first: a Debug Mac build without a provisioning profile cannot sign in to the stand-in (no
        // Keychain), and the tile then has a gateway nobody answers. A live read replaces it with the same numbers.
        if let context = MorePages.context {
            func iso(hours: Double) -> String {
                let formatter = ISO8601DateFormatter()
                return formatter.string(from: Date().addingTimeInterval(hours * 3600))
            }
            let friday = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 18, weekday: 6), matchingPolicy: .nextTime) ?? Date()
            let json = """
            {"model": "claude-sonnet-5-5", "provider": "anthropic", "providers": [
              {"slug": "anthropic", "name": "Anthropic", "authenticated": true, "models": ["claude-sonnet-5-5"],
               "usage": {"windows": [
                 {"label": "Session", "used_percent": 38, "resets_at": "\(iso(hours: 2 + 10.0 / 60))"},
                 {"label": "Weekly", "used_percent": 62, "resets_at": "\(ISO8601DateFormatter().string(from: friday))"},
                 {"label": "Opus weekly", "used_percent": 94, "resets_at": "\(ISO8601DateFormatter().string(from: friday))"},
                 {"label": "Credits", "used_percent": 19, "resets_at": "\(iso(hours: 17 * 24))"}]}}]}
            """
            if let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) {
                let profile = UsageLimitsLauncher.glanceProfile(context: context)
                ModelCatalogCache.shared.store(ModelOptions(json: value),
                                               for: ModelCatalogCache.Key(account: context.account.id, profile: profile, scope: "global"))
                log += "seeded the catalog for \(context.account.id) / \(profile)\n"
            }
        } else {
            log += "no pages context: the Limits tile has nothing to read\n"
        }

        // 1. Favorites: a Limits tile at every size, as the person would add them.
        let accountId = tabs.services.account?.id
        let savedTiles = UserDefaults.standard.data(forKey: QuickTileStore.key)
        let sizes: [QuickTileSize] = [.small, .wide, .tallCard, .large, .banner, .extraLarge]
        _ = QuickTileStore.save(QuickTileList(tiles: sizes.map { QuickTile(id: "limits-\($0.rawValue)", kind: .limits, size: $0) }, seeded: true),
                                notifySync: false)
        // The sidebar folded gives the page the room for three columns, where Banner and Extra Large are offered.
        if !MacSidebar.isCollapsed { bar.toggleCollapsed() }
        if let favorites = tabs.placedTab(tagged: PagesTabs.placeTag(QuickTileStore.rowID)) {
            split.switchPlace(to: favorites) { tabs.pick(favorites) }
        }
        try? await Task.sleep(for: .seconds(8))   // the tiles read the gateway
        func logTiles(_ label: String) {
            for tile in descendants(window, where: { $0.accessibilityIdentifier?.hasPrefix("quick-tile-") == true }) {
                let frame = tile.convert(tile.bounds, to: window)
                log += "\(label) \(tile.accessibilityIdentifier ?? "-") \(Int(frame.minX)) \(Int(frame.minY)) \(Int(frame.width)) \(Int(frame.height))\n"
            }
        }
        await shot("favorites", wait: 1)
        logTiles("top")
        // Further down the page: the tiles that did not fit.
        if let list = descendants(window, where: { ($0 as? UIScrollView)?.accessibilityIdentifier == "quick-actions.grid" }).first as? UIScrollView
            ?? (descendants(window, where: { $0.accessibilityIdentifier == "quick-actions.page" }).first.flatMap { page in
                descendants(page, where: { ($0 as? UIScrollView).map { $0.contentSize.height > $0.bounds.height } ?? false }).first as? UIScrollView }) {
            list.setContentOffset(CGPoint(x: 0, y: max(0, list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)), animated: false)
            await shot("favorites-end", wait: 1.2)
            logTiles("end")
        } else {
            log += "no scrolling list found\n"
        }
        log += "window \(Int(window.bounds.width)) x \(Int(window.bounds.height)) scale \(window.screen.scale)\n"

        if MacSidebar.isCollapsed { bar.toggleCollapsed() }

        // 2. Tools: Usage & Limits among them, open and folded.
        let place = tabs.placedTab(tagged: TabChoice.page(CommandCenterNames.limitsPageID).tag)
        log += "place: \(place.map { String(describing: type(of: $0)) } ?? "none") tool: \(tabs.pages?.toolIDs.contains(CommandCenterNames.limitsPageID) == true) "
            + "tools: \(tabs.pages?.toolIDs ?? [])\n"
        if let bots = tabs.controller(for: .sessions) ?? tabs.controller(for: .bots) { split.switchPlace(to: bots) { tabs.pick(bots) } }
        // Every Tool listed (the sidebar keeps the first four and \"N more\"), the sidebar's list scrolled to its end.
        let expandedKey = "HQMacSidebarToolsExpanded"
        let wasExpanded = UserDefaults.standard.object(forKey: expandedKey)
        UserDefaults.standard.set(true, forKey: expandedKey)
        bar.rebuild()
        try? await Task.sleep(for: .seconds(1))
        for scroll in descendants(bar, where: { $0 is UIScrollView }).compactMap({ $0 as? UIScrollView }) where scroll.contentSize.height > scroll.bounds.height {
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom), animated: false)
        }
        await shot("tools-open", wait: 1.5)
        log += "open rows with a tooltip: \(descendants(bar, where: { ($0 as? UIControl)?.toolTip?.contains("Limits") == true }).count)\n"

        bar.toggleCollapsed()
        await shot("tools-folded", wait: 1.6)
        // The folded rail's Tools menu lists the Tool rows' items as they are (a system menu cannot be photographed).
        let tools = tabs.placedTabs.filter { bar.isTool($0) }.compactMap { $0.tabBarItem }
        let actions = tools.map { (title: $0.title ?? "", image: SidebarEditing.menuImage($0)) }
        log += "folded Tools menu: \(actions.map { $0.title })\n"
        let rowHeight: CGFloat = 24, width: CGFloat = 260
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13)
        let height = rowHeight * CGFloat(actions.count) + 12
        let picture = UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { context in
            UIColor(white: 0.16, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            for (index, action) in actions.enumerated() {
                let y = 6 + CGFloat(index) * rowHeight
                if var image = action.image {
                    if image.isSymbolImage { image = image.applyingSymbolConfiguration(symbolConfig) ?? image }
                    image.withTintColor(.white, renderingMode: .alwaysOriginal)
                        .draw(in: CGRect(x: 12 + (18 - image.size.width) / 2, y: y + (rowHeight - image.size.height) / 2,
                                         width: image.size.width, height: image.size.height))
                }
                (action.title as NSString).draw(at: CGPoint(x: 40, y: y + 4), withAttributes: [.font: HQFont.face(ofSize: 13), .foregroundColor: UIColor.white])
            }
        }
        let menuFile = folder.appending(path: "\(name)-tools-folded-menu.png")
        try? picture.pngData()?.write(to: menuFile)
        post(menuFile)

        // 3. Placed by the person (Add to Sidebar): a row of the folded rail, with its name for the pointer.
        let storedTabs = UserDefaults.standard.object(forKey: accountId.map(TabOrder.key(for:)) ?? TabOrder.key)
        let storedSeparators = UserDefaults.standard.object(forKey: accountId.map(SidebarLayout.key(for:)) ?? SidebarLayout.key)
        SidebarEditing.add(.page(CommandCenterNames.limitsPageID))
        try? await Task.sleep(for: .seconds(1.5))
        log += "placed: \(TabOrder.tabs(for: accountId).contains(.page(CommandCenterNames.limitsPageID))) tool now: "
            + "\(tabs.pages?.toolIDs.contains(CommandCenterNames.limitsPageID) == true)\n"
        log += "folded rail tooltips: \(descendants(bar, where: { ($0 as? UIControl)?.toolTip?.contains("Limits") == true }).compactMap { ($0 as? UIControl)?.toolTip })\n"
        await shot("tools-placed-folded", wait: 1)

        // 4. A pick opens the sheet and selects nothing (the route a click, ⌘n and Open Quickly share).
        let before = tabs.selectedViewController
        if let place = tabs.placedTab(tagged: TabChoice.page(CommandCenterNames.limitsPageID).tag) {
            split.switchPlace(to: place) { tabs.pick(place) }
        }
        try? await Task.sleep(for: .seconds(3))
        var top = window.rootViewController
        while let next = top?.presentedViewController { top = next }
        log += "pick: selection kept \(tabs.selectedViewController === before) · sheet \(top.map { String(describing: type(of: $0)) } ?? "-")\n"
        await shot("tools-picker", wait: 1)
        if let sheet = top?.viewIfLoaded?.window, sheet !== window { shoot(sheet, to: folder.appending(path: "\(name)-tools-picker-window.png")) }
        top?.dismiss(animated: false)

        // Put back what was there.
        UserDefaults.standard.set(storedTabs, forKey: accountId.map(TabOrder.key(for:)) ?? TabOrder.key)
        UserDefaults.standard.set(storedSeparators, forKey: accountId.map(SidebarLayout.key(for:)) ?? SidebarLayout.key)
        UserDefaults.standard.set(savedTiles, forKey: QuickTileStore.key)
        UserDefaults.standard.set(wasExpanded, forKey: expandedKey)
        write()
    }
}
#endif
