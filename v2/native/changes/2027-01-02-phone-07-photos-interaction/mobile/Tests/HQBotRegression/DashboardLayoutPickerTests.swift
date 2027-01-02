import Foundation
import SwiftUI
import Testing
import UIKit
@testable import HermesHQNative

/// Tiles' layout button (`DashboardLayoutPicker`): a new title is drawn on the page pills' centre line at once, with
/// no scroll or later layout to put it right.
@MainActor
struct DashboardLayoutPickerTests {
    private func find(_ id: String, in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityIdentifier == id { return button }
        for child in view.subviews { if let found = find(id, in: child) { return found } }
        return nil
    }

    /// The page's own wiring: the band is laid out from `viewDidLayoutSubviews`.
    private final class Host: UIViewController {
        var header: DashboardPagesHeader?
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            header?.layout()
        }
    }

    @Test func titleStaysCentredThroughLayoutChanges() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = Host()
        let list = UIScrollView(frame: window.bounds)
        controller.view.addSubview(list)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        let header = DashboardPagesHeader(actions: DashboardPageActions(select: { _ in }, add: {}, rename: { _ in },
                                                                       move: { _, _ in }, delete: { _ in }))
        header.install(in: controller, list: list, backdrop: nil)
        controller.header = header
        header.update(pages: [DashboardPage(id: DashboardPage.mainId, name: "Main")], current: DashboardPage.mainId, counts: [:])
        let menu = UIMenu(children: [UIAction(title: "List") { _ in }])
        // No layout is forced here: the app's own passes are all the button gets.
        func settle() async throws { try await Task.sleep(for: .milliseconds(600)) }
        for title in ["Grid", "List", "Grid", "Cards", "List", "Cards · Research", "List"] {
            header.updateLayout(title, menu: menu)
            try await settle()
            let button = try #require(find("pins.view", in: controller.view))
            let label = try #require(button.titleLabel)
            let frame = label.convert(label.bounds, to: button)
            #expect(abs(frame.midY - button.bounds.midY) <= 1, "\(title): label \(frame) in \(button.bounds)")
            #expect(frame.minX >= -0.5, "\(title): first letter inside the button, \(frame)")
            #expect(label.bounds.width + 0.5 >= label.intrinsicContentSize.width || title.count > 8,
                    "\(title): whole word, \(label.bounds.width) of \(label.intrinsicContentSize.width)")
        }
    }
}
