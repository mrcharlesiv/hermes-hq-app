#if DEBUG
import SwiftUI
import WidgetKit

/// DEBUG launch argument `-WatchComplications [<icon name>]`: the complication's face (`OpenHQFace`, the same view the
/// extension shows) in every family, full colour and tinted, for repeatable screenshots; the pictures come from the
/// extension's own bundle. A watch face's accent tint is only approximated here (a colour multiplied over the greyscale
/// picture): the real tinting is the system's. Compiled out of Release.
struct WatchComplicationGallery: View {
    let icon: String?

    /// The icon name after the flag (`-WatchComplications AppIcon-Matrix`); nil with the flag alone or when absent.
    static func request(_ arguments: [String]) -> WatchComplicationGallery? {
        guard let flag = arguments.firstIndex(of: "-WatchComplications") else { return nil }
        let next = arguments.indices.contains(flag + 1) ? arguments[flag + 1] : nil
        return WatchComplicationGallery(icon: next.flatMap { $0.hasPrefix("-") ? nil : $0 })
    }

    private var bundle: Bundle {
        Bundle(url: Bundle.main.bundleURL.appendingPathComponent("PlugIns/HermesWatchComplication.appex")) ?? .main
    }

    private func face(_ family: WidgetFamily, _ rendering: WidgetRenderingMode) -> some View {
        OpenHQFace(family: family, icon: icon, rendering: rendering, bundle: bundle)
            .foregroundStyle(rendering == .fullColor ? Color.white : Color(red: 0.55, green: 0.85, blue: 1))
            .colorMultiply(rendering == .fullColor ? .white : Color(red: 0.55, green: 0.85, blue: 1))
    }

    private func slot<V: View>(_ family: WidgetFamily, _ rendering: WidgetRenderingMode, width: CGFloat, height: CGFloat, @ViewBuilder _ content: () -> V) -> some View {
        content().frame(width: width, height: height)
            .background(Color.white.opacity(0.14), in: family == .accessoryCircular || family == .accessoryCorner ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 12)))
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(0..<2, id: \.self) { index in
                    let mode: WidgetRenderingMode = index == 0 ? .fullColor : .accented
                    slot(.accessoryCircular, mode, width: 40, height: 40) { face(.accessoryCircular, mode) }
                    slot(.accessoryCorner, mode, width: 40, height: 40) { face(.accessoryCorner, mode) }
                }
            }
            slot(.accessoryRectangular, .fullColor, width: 168, height: 48) { face(.accessoryRectangular, .fullColor).padding(.horizontal, 8) }
            slot(.accessoryRectangular, .accented, width: 168, height: 48) { face(.accessoryRectangular, .accented).padding(.horizontal, 8) }
            HStack(spacing: 6) {
                face(.accessoryInline, .fullColor).font(.system(size: 12))
                face(.accessoryInline, .accented).font(.system(size: 12))
            }
            Text(WatchIcon.assetName(icon, tinted: false)).font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}
#endif
