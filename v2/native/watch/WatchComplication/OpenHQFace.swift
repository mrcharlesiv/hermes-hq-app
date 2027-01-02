import SwiftUI
import WidgetKit

/// The complication's picture: the app icon the iPhone wears (`WatchIcon`), in each family. Compiled into the
/// complication and, for the DEBUG gallery (`WatchComplicationGallery`), into the watch app, which then reads the pictures
/// from the complication's bundle (`bundle`).
struct OpenHQFace: View {
    var family: WidgetFamily
    /// The name the iPhone sent (`WatchHandoff.icon`); nil: the app's own icon.
    var icon: String?
    /// Full colour where the face allows it; accented and vibrant faces tint, so they get the greyscale picture.
    var rendering: WidgetRenderingMode = .fullColor
    var bundle: Bundle = .main

    private var tinted: Bool { rendering != .fullColor }

    /// The icon as the Home Screen draws it: a rounded square (a full-bleed picture in a circle would lose its corners).
    private var picture: some View {
        Image(WatchIcon.assetName(icon, tinted: tinted), bundle: bundle)
            .resizable()
            .interpolation(.high)
            .widgetAccentedRenderingMode(tinted ? .accentedDesaturated : .fullColor)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(Rounded())
            .accessibilityHidden(true)
    }

    /// A rounded square of `fraction` of the room, centred. 0.81 keeps the corners of an icon inside a circle.
    private func fitted(_ fraction: CGFloat) -> some View {
        GeometryReader { box in
            let side = min(box.size.width, box.size.height) * fraction
            picture.frame(width: side, height: side).position(x: box.size.width / 2, y: box.size.height / 2)
        }
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            // Inline has room for a line of text and a template symbol, not a picture.
            Label("HQ", systemImage: "bubble.left.and.bubble.right")
        case .accessoryRectangular:
            HStack(spacing: 8) {
                picture.frame(width: 38, height: 38)
                Text("HQ").font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
        case .accessoryCorner:
            fitted(1).widgetLabel { Text("HQ") }
        default:
            fitted(0.84)
        }
    }
}

/// The icon's corners (iOS draws them at 22.37% of the side).
private nonisolated struct Rounded: Shape {
    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: min(rect.width, rect.height) * 0.2237, style: .continuous).path(in: rect)
    }
}
