import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct AttachedNotePresentationTests {
    @Test func twoPicturesKeepTheJoinedCaption() async throws {
        let caption = "Blue paper\n[Attached to this message: image 1]\n\nGreen paper\n[Attached to this message: image 2]"
        func picture(_ color: UIColor, label: String) -> JSONValue {
            let data = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 150)).pngData { context in
                color.setFill(); context.fill(CGRect(x: 0, y: 0, width: 240, height: 150))
                (label as NSString).draw(at: CGPoint(x: 24, y: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 24), .foregroundColor: UIColor.white])
            }
            return ["type": "image_url", "image_url": ["url": .string("data:image/png;base64," + data.base64EncodedString())]]
        }
        let h = try ChatHarness(stored: "attached-image-evidence-" + UUID().uuidString)
        h.setPage("24", rows: [["id": 42, "role": "user", "content": .array([
            ["type": "text", "text": .string(caption)], picture(.systemBlue, label: "Blue paper"), picture(.systemGreen, label: "Green paper")]),
            "display_metadata": ["submission_ids": ["send-blue", "send-green"], "submission_id": "send-blue"]]])
        let live = h.make()
        live.title = "Ivy"; live.botName = "Ivy"
        #expect(await h.open())
        defer { live.stopObserving() }
        #expect(live.messages.filter { $0.role == .user }.map(\.plainText) == ["Blue paper\n\nGreen paper"])
        let chat = ChatViewController(session: live)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UINavigationController(rootViewController: chat)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(500))
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let png = try #require(image.pngData())
        Testing.Attachment.record(png, named: "joined-caption.png")
    }
}
