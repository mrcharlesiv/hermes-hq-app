// [mac-ui-issues] Owner 2026-11-09 ("really refine the app"): the sidebar's places didn't agree on where a page's
// title goes. Sessions, Jobs, Kanban, Artifacts and More lead the bar with it (a tab's inline title); the Tools made
// from More's rows (Files, Changes, Tiles, Tasks, Status & Maintenance, Marketplace, Terminal, Usage…) are pushed-page
// classes standing as a place's first page, so theirs sat in the middle of the bar. A place's first page now leads
// the bar with its title too. Not the inline large title: that one moves to the middle once rows scroll under the bar
// unless the page pins it (`ListBarAppearance.pinTitle`), which these pages don't.

#if targetEnvironment(macCatalyst)
import UIKit

@MainActor
enum MacPlaceTitle {
    private static var markKey: UInt8 = 0
    private static var watchKey: UInt8 = 0

    /// `page` is a sidebar place's first page: its title leads the bar when it first shows.
    static func mark(_ page: UIViewController) {
        objc_setAssociatedObject(page, &markKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Before a place's first page shows. The page's own bar is made by then (its view is loaded here), so a page with
    /// leading buttons or a title view of its own keeps them.
    static func leadIfMarked(_ page: UIViewController) {
        guard objc_getAssociatedObject(page, &markKey) != nil else { return }
        lead(page)
    }

    /// [mac-ui-issues] A page of the Settings window (the right side's stack): its title leads the bar too, after Back
    /// on a page a row opened, as System Settings names its pages. Settings in the main window's pane keeps the app's
    /// pushed-page title.
    static func leadInSettingsPane(_ page: UIViewController, in stack: UINavigationController) {
        guard stack.parent is SettingsRootController || stack is MacSettingsNavigationController else { return }
        lead(page, afterBack: stack.viewControllers.first !== page)
    }

    /// [Mac UI check 2026-11-13] V17, owner: "Unify". Every page of the main window leads its bar with its title, as
    /// the places and the Settings window do: a page opened in the right pane (Capabilities, Gateway, Passwords…) at
    /// the left, and a page pushed over another after Back ("‹ Capabilities  Skills"), not centred. A chat keeps its
    /// own centred header (the bot and its model), and a page with a title view or leading buttons of its own keeps them.
    static func leadPage(_ page: UIViewController, in stack: UINavigationController) {
        guard !(stack.parent is SettingsRootController), !(stack is MacSettingsNavigationController), !(page is ChatViewController),
              !(page is DetailPlaceholderViewController) else { return }
        let root = stack.viewControllers.first === page
        if root {
            // A tab's first page leads by its own inline title or `mark`; the right pane's first page leads here.
            guard stack is DetailNavigationController else { return }
            lead(page)
        } else {
            lead(page, afterBack: true)
        }
    }

    private final class LeadWatch {
        let observations: [NSKeyValueObservation]
        let leading: NSLayoutConstraint
        init(observations: [NSKeyValueObservation], leading: NSLayoutConstraint) {
            self.observations = observations
            self.leading = leading
        }
    }

    private static func lead(_ page: UIViewController, afterBack: Bool = false) {
        if let existing = objc_getAssociatedObject(page, &watchKey) as? LeadWatch {
            page.navigationItem.leftItemsSupplementBackButton = afterBack
            existing.leading.constant = afterBack ? dp(2) : max(0, MacCanvas.pageLeading - dp(10))
            return
        }
        page.loadViewIfNeeded()
        let item = page.navigationItem
        // [all-gateways] The gateway selector's item may stand there already: the title goes before it.
        let selectorOnly = (item.leftBarButtonItems ?? []).allSatisfy { $0 is SelectorItem }
        guard item.titleView == nil, selectorOnly, item.largeTitleDisplayMode != .inline else { return }
        item.leftItemsSupplementBackButton = afterBack
        let label = PlaceTitleLabel()
        label.font = MacType.pageTitle
        label.textColor = HQPalette.label
        label.adjustsFontForContentSizeCategory = true
        label.text = item.title ?? page.title
        label.accessibilityTraits = .header
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Whole-page tools align to `MacCanvas.pageLeading` (20 pt); UIKit starts bar items ~10 pt from the edge.
        let box = UIView()
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        let leading = label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: afterBack ? dp(2) : max(0, MacCanvas.pageLeading - dp(10)))
        NSLayoutConstraint.activate([
            leading,
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            label.topAnchor.constraint(equalTo: box.topAnchor),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        let lead = UIBarButtonItem(customView: box)
        lead.hidesSharedBackground = true   // words on the bar, not a glass button
        item.leftBarButtonItems = [lead] + (item.leftBarButtonItems ?? [])
        item.titleView = UIView()           // the middle of the bar stays empty; `title` still names the page (Back, VoiceOver)
        // A page that renames itself (Gateway → Gateways, a folder) renames the label.
        let watch = [item.observe(\.title, options: [.new]) { [weak label, weak page] item, _ in
            MainActor.assumeIsolated { label?.text = item.title ?? page?.title}
        }, page.observe(\.title, options: [.new]) { [weak label, weak item] page, _ in
            MainActor.assumeIsolated { label?.text = item?.title ?? page.title}
        }]
        objc_setAssociatedObject(page, &watchKey, LeadWatch(observations: watch, leading: leading), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    // MARK: [all-gateways] The page's gateway selector

    /// The bar item that holds a place's gateway selector (spec 3x-all-gateways §2), and the watch that puts it back.
    final class SelectorItem: UIBarButtonItem {
        var watches: [NSKeyValueObservation] = []
    }
    private static var selectorKey: UInt8 = 0

    static func isMarked(_ page: UIViewController) -> Bool { objc_getAssociatedObject(page, &markKey) != nil }

    /// [all-gateways] A place's first page shows its gateway selector (spec 3x-all-gateways §2) on its bar. Its bar
    /// leads with its title or with its own items (Tasks' view picker, a tool's name and pop-up), and draws no large
    /// subtitle, so the selector is an item of its own after them. A page sets its items again as it changes (Tasks
    /// does with its view): the selector goes back after them at once (a watch on the item's leading items), and the
    /// bar checks again as it lays out (`TallTouchNavigationBar`). A page with an inline title draws it under the title
    /// instead, as the Bots list does. nil takes it off.
    static func setSelector(_ view: UIView?, for page: UIViewController) {
        let item = page.navigationItem
        if let old = objc_getAssociatedObject(item, &selectorKey) as? SelectorItem, old.customView !== view {
            old.watches.forEach { $0.invalidate() }
            old.watches = []
            if let items = item.leftBarButtonItems, items.contains(where: { $0 === old }) {
                item.leftBarButtonItems = items.filter { $0 !== old }
            }
            if let oldView = old.customView, item.largeSubtitleView === oldView { item.largeSubtitleView = nil }
            objc_setAssociatedObject(item, &selectorKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        if let view, objc_getAssociatedObject(item, &selectorKey) == nil {
            let selector = SelectorItem(customView: view)
            selector.hidesSharedBackground = true   // words and a chevron on the bar, as the title's
            selector.watches = [
                item.observe(\.leftBarButtonItems) { item, _ in MainActor.assumeIsolated { MacPlaceTitle.placeSelector(in: item) } },
                item.observe(\.leftBarButtonItem) { item, _ in MainActor.assumeIsolated { MacPlaceTitle.placeSelector(in: item) } },
            ]
            objc_setAssociatedObject(item, &selectorKey, selector, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        placeSelector(in: item)
    }

    /// The page's own leading items: the bar's list without the gateway selector this file keeps after them. A page
    /// that compares its items with what it wants (Tasks) or counts them (the list toggle) uses this, or the selector
    /// makes every comparison differ and the page sets its items again each pass.
    static func ownLeadingItems(of item: UINavigationItem) -> [UIBarButtonItem] {
        (item.leftBarButtonItems ?? []).filter { !($0 is SelectorItem) }
    }

    /// The selector `setSelector` gave `page`, if any.
    static func selector(for page: UIViewController) -> UIView? {
        (objc_getAssociatedObject(page.navigationItem, &selectorKey) as? SelectorItem)?.customView
    }

    /// The selector after the page's own leading items (once), or under an inline title. Nothing to do while it stands.
    static func placeSelector(in item: UINavigationItem) {
        guard let selector = objc_getAssociatedObject(item, &selectorKey) as? SelectorItem, let view = selector.customView else { return }
        var items = item.leftBarButtonItems ?? []
        if item.largeTitleDisplayMode == .inline {
            if items.contains(where: { $0 === selector }) { item.leftBarButtonItems = items.filter { $0 !== selector } }
            if item.largeSubtitleView !== view { item.largeSubtitleView = view }
            return
        }
        if item.largeSubtitleView === view { item.largeSubtitleView = nil }
        guard items.last !== selector else { return }
        items.removeAll { $0 === selector }
        item.leftBarButtonItems = items + [selector]
    }
}

/// A place's title at UI Scale: View › Make Text Bigger (or Settings › UI Scale) changed every other text and left the
/// title at the size it opened with (`adjustsFontForContentSizeCategory` follows the system's text size alone).
private final class PlaceTitleLabel: UILabel {
    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([ThemeGenerationTrait.self, UITraitPreferredContentSizeCategory.self]) { (label: PlaceTitleLabel, _) in
            label.refreshFont()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func themeChanged() { refreshFont() }

    override var text: String? { didSet { track() } }

    /// [portal] The display face's tracking (`ThemeChrome.titleAttributes`): a label's `font` carries none, so the
    /// bar's own titles were tracked and these were not. Nothing for any other font.
    private var tracked = false
    private func track() {
        guard let words = text, let font = self.font else { return }
        guard let kern = ThemeChrome.titleAttributes(font)[.kern] else {
            // Leaving Portal: the plain words again, as every other look sets them.
            if tracked { tracked = false; attributedText = NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: textColor ?? HQPalette.label]) }
            return
        }
        tracked = true
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor ?? HQPalette.label, .kern: kern]
        if let line = ThemeChrome.titleLine(font) { attributes[.paragraphStyle] = line }
        attributedText = NSAttributedString(string: words, attributes: attributes)
    }

    private func refreshFont() {
        let next = MacType.pageTitle
        guard font != next else { return }
        font = next
        track()
        invalidateIntrinsicContentSize()
        superview?.invalidateIntrinsicContentSize()
        superview?.setNeedsLayout()
    }
}
#endif
