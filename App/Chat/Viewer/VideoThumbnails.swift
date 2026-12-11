// Poster frame and metadata cache for inline chat video cards (`VideoCardView`): extracts a thumbnail and duration
// off the main thread with AVFoundation, caches them under the account's `MediaStore` (`video-posters/`), and keeps
// decoded posters in memory so scrolling never re-decodes.

import AVFoundation
import Foundation
import UIKit

nonisolated struct VideoMeta: Codable, Sendable, Equatable {
    var duration: Double?
    var pixelWidth: Int?
    var pixelHeight: Int?
    var byteSize: Int64?
    var playable: Bool
}

struct VideoPoster {
    var image: UIImage?
    var meta: VideoMeta
    var fileURL: URL?
}

@MainActor final class VideoThumbnails {
    static let shared = VideoThumbnails()

    private final class Entry: NSObject {
        let poster: VideoPoster
        init(_ poster: VideoPoster) { self.poster = poster }
    }

    private let memory = NSCache<NSString, Entry>()
    private var inflight: [String: Task<VideoPoster, Error>] = [:]

    private init() {
        memory.countLimit = 80
    }

    /// Formatted playback time: `0:45`, `2:08`, `1:05:12`.
    nonisolated static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    /// Subtitle for a video card: e.g. `"MP4 · 0:45 · 4.2 MB"`, or `"MP4"` before metadata arrives.
    nonisolated static func detail(name: String, meta: VideoMeta?) -> String {
        var parts: [String] = []
        if let word = MediaKinds.typeWord(name) { parts.append(word) }
        if let duration = meta?.duration, duration.isFinite, duration > 0 {
            parts.append(formatDuration(duration))
        }
        if let bytes = meta?.byteSize, bytes > 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            parts.append(formatted)
        }
        return parts.isEmpty ? "Video" : parts.joined(separator: " · ")
    }

    func cached(path: String, name: String, context: MediaContext) -> VideoPoster? {
        let key = MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
        guard var hit = memory.object(forKey: key as NSString)?.poster else { return nil }
        if hit.fileURL == nil || !FileManager.default.fileExists(atPath: hit.fileURL!.path) {
            hit.fileURL = MediaLoader.shared.cachedFile(path: path, name: name, context: context)
        }
        return hit
    }

    func clearMemory() {
        memory.removeAllObjects()
    }

    /// Loads poster + metadata for a gateway video. Checks memory, then disk poster cache, then local video file,
    /// and finally prefetches the video (up to `MediaLoader.videoPrefetchCeiling`) when `prefetch` is true.
    func load(path: String, name: String, context: MediaContext, prefetch: Bool = true) async throws -> VideoPoster {
        let key = MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
        if let hit = cached(path: path, name: name, context: context) {
            if hit.fileURL != nil || !prefetch { return hit }
        }
        if let existing = inflight[key] {
            return try await existing.value
        }
        let store = MediaLoader.shared.store(for: context.accountId)
        let localFile = MediaLoader.shared.cachedFile(path: path, name: name, context: context)
        let task = Task<VideoPoster, Error> {
            // 1. Disk poster cache (instant, avoids re-running AVAssetImageGenerator).
            if let disk = await Self.readDiskPoster(store: store, key: key) {
                let poster = VideoPoster(image: disk.image, meta: disk.meta, fileURL: localFile)
                self.memory.setObject(Entry(poster), forKey: key as NSString)
                // If we also want the file ready for instant playback and it's not cached yet, prefetch silently.
                if localFile == nil, prefetch, (disk.meta.byteSize ?? 0) <= MediaLoader.videoPrefetchCeiling {
                    if let fetched = try? await MediaLoader.shared.prefetchVideo(path: path, name: name, context: context) {
                        let updated = VideoPoster(image: disk.image, meta: disk.meta, fileURL: fetched)
                        self.memory.setObject(Entry(updated), forKey: key as NSString)
                        return updated
                    }
                }
                return poster
            }
            // 2. Local file already on disk, or prefetch from gateway (up to 64 MB).
            let fileURL: URL
            if let localFile {
                fileURL = localFile
            } else if prefetch {
                fileURL = try await MediaLoader.shared.prefetchVideo(path: path, name: name, context: context)
            } else {
                return VideoPoster(image: nil, meta: VideoMeta(duration: nil, pixelWidth: nil, pixelHeight: nil, byteSize: nil, playable: true), fileURL: nil)
            }
            let poster = await self.extractAndStore(from: fileURL, store: store, key: key)
            return poster
        }
        inflight[key] = task
        defer { inflight[key] = nil }
        return try await task.value
    }

    /// Extracts and caches poster + metadata from an already-downloaded local video file.
    func extract(from url: URL, path: String, context: MediaContext) async -> VideoPoster {
        let store = MediaLoader.shared.store(for: context.accountId)
        let key = MediaStore.gatewayKey(accountId: context.accountId, profile: context.profile, path: path)
        return await extractAndStore(from: url, store: store, key: key)
    }

    private func extractAndStore(from url: URL, store: MediaStore, key: String) async -> VideoPoster {
        let extracted = await Self.extractOffMain(from: url, store: store, key: key)
        let poster = VideoPoster(image: extracted.image, meta: extracted.meta, fileURL: url)
        memory.setObject(Entry(poster), forKey: key as NSString)
        return poster
    }

    private nonisolated static func posterFolder(in store: MediaStore) -> URL {
        store.root.appending(path: "video-posters", directoryHint: .isDirectory)
    }

    private nonisolated static func readDiskPoster(store: MediaStore, key: String) async -> (image: UIImage?, meta: VideoMeta)? {
        await Task.detached(priority: .userInitiated) {
            let folder = posterFolder(in: store)
            let hash = MediaStore.hash(key)
            let metaURL = folder.appending(path: hash + ".json")
            let imageURL = folder.appending(path: hash + ".jpg")
            guard let data = try? Data(contentsOf: metaURL),
                  let meta = try? JSONDecoder().decode(VideoMeta.self, from: data) else { return nil }
            let image = (try? Data(contentsOf: imageURL)).flatMap(UIImage.init(data:))
            return (image, meta)
        }.value
    }

    /// Reads duration, natural dimensions, playability, and a poster frame off the main thread.
    nonisolated static func inspect(url: URL, maxPixel: CGFloat = 960) async -> (image: UIImage?, meta: VideoMeta) {
        let byteSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let asset = AVURLAsset(url: url)
        let playable = (try? await asset.load(.isPlayable)) ?? false
        let rawDuration = try? await asset.load(.duration)
        let duration: Double? = {
            guard let rawDuration, rawDuration.isNumeric, !rawDuration.isIndefinite else { return nil }
            let s = CMTimeGetSeconds(rawDuration)
            return (s.isFinite && s > 0) ? s : nil
        }()
        var pixelWidth: Int?
        var pixelHeight: Int?
        if let tracks = try? await asset.loadTracks(withMediaType: .video), let track = tracks.first {
            if let natural = try? await track.load(.naturalSize), let transform = try? await track.load(.preferredTransform) {
                let transformed = natural.applying(transform)
                let w = Int(abs(transformed.width).rounded())
                let h = Int(abs(transformed.height).rounded())
                if w > 0 && h > 0 { pixelWidth = w; pixelHeight = h }
            }
        }
        var posterImage: UIImage?
        if playable {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
            let sampleTime: CMTime = {
                guard let duration, duration > 0.2 else { return .zero }
                return CMTime(seconds: min(0.5, duration * 0.1), preferredTimescale: 600)
            }()
            if let cg = try? await generator.image(at: sampleTime).image {
                posterImage = UIImage(cgImage: cg)
            } else if sampleTime != .zero, let cg = try? await generator.image(at: .zero).image {
                posterImage = UIImage(cgImage: cg)
            }
        }
        let meta = VideoMeta(duration: duration, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                             byteSize: byteSize > 0 ? byteSize : nil, playable: playable)
        return (posterImage, meta)
    }

    private nonisolated static func extractOffMain(from url: URL, store: MediaStore, key: String) async -> (image: UIImage?, meta: VideoMeta) {
        await Task.detached(priority: .userInitiated) {
            let result = await inspect(url: url)
            let folder = posterFolder(in: store)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let hash = MediaStore.hash(key)
            if let metaData = try? JSONEncoder().encode(result.meta) {
                try? metaData.write(to: folder.appending(path: hash + ".json"), options: .atomic)
            }
            if let jpeg = result.image?.jpegData(compressionQuality: 0.82) {
                try? jpeg.write(to: folder.appending(path: hash + ".jpg"), options: .atomic)
            }
            store.noteWrite()
            return result
        }.value
    }
}
