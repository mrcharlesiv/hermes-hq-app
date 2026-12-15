// [usage-limits] #1243: a sidebar place that opens a sheet instead of a page (Usage & Limits: `MoreRow.action`). It is a
// place like any other for the sidebar's lists (Tools, Add to Sidebar, Settings › Tabs, move and remove, the folded
// rail's menu), but picking it never selects it: the sheet opens over what is on show, which stays on show. Every route
// that picks a place (a sidebar click, ⌘1…⌘9, Open Quickly, More search) ends in `MainTabController.pick`/`show` or
// `RootSplitController.switchPlace`, which ask `run` first, so one pick opens exactly one sheet.

import UIKit

#if targetEnvironment(macCatalyst)
final class SheetPlaceController: UINavigationController {
    /// Opens the sheet; `anchor` is the row that was picked, for a popover to point at (nil: no row, e.g. a shortcut).
    var open: (@MainActor (UIView?) -> Void)?

    /// Opens the sheet when `controller` is a sheet place; true when it was (nothing else should select it).
    @MainActor @discardableResult
    static func run(_ controller: UIViewController?, anchor: UIView? = nil) -> Bool {
        guard let place = controller as? SheetPlaceController else { return false }
        place.open?(anchor)
        return true
    }
}
#endif
