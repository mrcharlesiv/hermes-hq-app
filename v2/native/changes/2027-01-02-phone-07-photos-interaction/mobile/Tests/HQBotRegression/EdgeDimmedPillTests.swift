import SwiftUI
import UIKit
import Testing
@testable import HermesHQNative

@MainActor struct RailRenderingTests {
    // The part above the pills must still show the rail's material, not a strip of page-colored ink.
    @Test func clippedLabelsLeaveTheRailBackgroundAlone() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let rail = ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(["Today", "Projects", "Reference", "Later"], id: \.self) { name in
                    Text(name).font(.body).frame(width: 100, height: 36)
                        .hqPickGlass(name == "Today", in: Capsule(), prominent: true)
                }
            }.hqPickGlassRow().padding(.vertical, 24)
        }.frame(width: 290, height: 84).hqScrollEdgeFade(width: 20, preservesGlass: true)
        let host = UIHostingController(rootView: rail)
        host.view.backgroundColor = UIColor(red: 0.26, green: 0.59, blue: 0.72, alpha: 1)
        let parent = UIViewController()
        parent.view.backgroundColor = .systemGroupedBackground
        window.rootViewController = parent
        window.isHidden = false
        parent.addChild(host)
        host.view.frame = CGRect(x: parent.view.bounds.midX - 160, y: 120, width: 320, height: 110)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        defer { window.isHidden = true; window.rootViewController = nil }
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            try await Task.sleep(for: .milliseconds(500))
            // Compare samples inside the rail but 18 pt above the glass, in the same color space.
            let center = host.view.convert(CGPoint(x: host.view.bounds.midX, y: host.view.bounds.midY), to: window)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let rect = CGRect(x: center.x - 145, y: center.y - 42, width: 290, height: 84)
            let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
                window.drawHierarchy(in: window.bounds.offsetBy(dx: -rect.minX, dy: -rect.minY), afterScreenUpdates: true)
            }
            let cg = try #require(image.cgImage)
            let data = try #require(cg.dataProvider?.data)
            let bytes = try #require(CFDataGetBytePtr(data))
            let row = 4 * cg.bytesPerRow
            let stride = cg.bitsPerPixel / 8
            let changes = (0..<stride).map { abs(Int(bytes[row + 287 * stride + $0]) - Int(bytes[row + 145 * stride + $0])) }
            #expect((changes.max() ?? 0) < 16)
        }
    }
}

/// Rails of live glass pills hint at more by dimming the pills that pass an edge (no painted gradient over them).
struct EdgeDimmedPillTests {
    private func hidden(at x: CGFloat) -> CGFloat {
        // An 80 pt pill whose left edge is `x` points into a 270 pt rail.
        EdgeDimmedPill.hidden(width: 80, visible: CGRect(x: -x, y: 0, width: 270, height: 44))
    }

    @Test func aPillDimsAsItLeavesEitherEdge() {
        #expect(hidden(at: 100) == 0)
        #expect(hidden(at: -40) == 0.5 && hidden(at: 230) == 0.5, "both edges alike")
        #expect(hidden(at: 400) == 1)
        #expect(EdgeDimmedPill.opacity(hidden: 0) == 1, "whole on screen")
        #expect(EdgeDimmedPill.opacity(hidden: 0.25) < 0.8, "a clipped pill reads as more to scroll to")
        #expect(abs(EdgeDimmedPill.opacity(hidden: 1) - 0.3) < 0.001, "never gone")
    }
}
