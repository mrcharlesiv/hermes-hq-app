import SwiftUI
import UIKit
import ImageIO
import WatchKit

/// The one portrait cache of the watch app (#1149 v7): the carousel, the list, the chat's bar and the bot menu draw the
/// same decoded image, each at its own size. A portrait view asks for its image when it appears (`WatchRemoteAvatar`).
enum WatchAvatarImages {
    /// The biggest a portrait is ever drawn: the resting carousel portrait is at most the screen's width less 16 pt.
    /// A face file bigger than that is decoded down to it (off the main thread, `WatchAvatarLoader`) instead of held
    /// at its file size.
    @MainActor static let shared: WatchAvatarLoader<UIImage> = {
        let device = WKInterfaceDevice.current()
        let pixels = Int(((device.screenBounds.width - 16) * device.screenScale).rounded(.up))
        return WatchAvatarLoader<UIImage>(decode: { thumbnail($0, maxPixels: pixels) })
    }()

    /// The picture at most `maxPixels` on its longer side, fully decoded now (not at first draw); smaller ones as they are.
    nonisolated static func thumbnail(_ data: Data, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return UIImage(data: data) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard maxPixels > 0, max(width, height) > maxPixels else { return UIImage(data: data) }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return UIImage(data: data) }
        return UIImage(cgImage: image)
    }
}

/// A bot's face from a file (or an address): the initial until the image is there, then the image; a read that failed
/// is tried again (`WatchAvatarLoader`), and a face that arrives later replaces the initial.
struct WatchRemoteAvatar<Placeholder: View>: View {
    let url: URL
    @ViewBuilder let placeholder: () -> Placeholder
    private let loader = WatchAvatarImages.shared

    var body: some View {
        Group {
            if let image = loader.image(for: url) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                placeholder()
            }
        }
        // Asks again only when this face's own file changed (`WatchAvatarLoader.invalidate(_:)`).
        .task(id: AvatarAsk(url: url, version: loader.version(for: url))) { loader.request(url) }
    }

    private struct AvatarAsk: Hashable { let url: URL; let version: Int }
}
