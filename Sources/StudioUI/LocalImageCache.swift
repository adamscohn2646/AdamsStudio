import AppKit
import Foundation
import ImageIO

/// Thread-safe in-memory cache for full-resolution images and downsampled thumbnails.
/// Eliminates synchronous main-thread PNG disk decoding on every SwiftUI keystroke or drag tick
/// and keeps thumbnail ImageIO memory small.
public final class LocalImageCache: @unchecked Sendable {
    public static let shared = LocalImageCache()

    private let fullCache: NSCache<NSString, NSImage>
    private let thumbCache: NSCache<NSString, NSImage>

    public init() {
        let full = NSCache<NSString, NSImage>()
        full.countLimit = 24
        full.totalCostLimit = 96 * 1024 * 1024 // 96 MB cap for full-res stage images
        self.fullCache = full

        let thumb = NSCache<NSString, NSImage>()
        thumb.countLimit = 250
        thumb.totalCostLimit = 32 * 1024 * 1024 // 32 MB cap for downsampled thumbnails
        self.thumbCache = thumb
    }

    /// Returns a cached full-resolution image for `url`, loading from disk only on cache miss.
    public func fullImage(for url: URL) -> NSImage? {
        let key = url.path as NSString
        if let cached = fullCache.object(forKey: key) {
            return cached
        }
        guard let image = NSImage(contentsOf: url) else { return nil }
        let pixelCost = max(1, Int(image.size.width * image.size.height * 4))
        fullCache.setObject(image, forKey: key, cost: pixelCost)
        return image
    }

    /// Loads (or retrieves from cache) a downsampled thumbnail off the calling thread using ImageIO.
    public func loadThumbnail(url: URL, maxPixelSize: CGFloat) async -> NSImage? {
        let bucket = max(32, Int((maxPixelSize * 2.0).rounded()))
        let cacheKey = "\(url.path)#\(bucket)" as NSString
        if let cached = thumbCache.object(forKey: cacheKey) {
            return cached
        }

        let image: NSImage? = await Task.detached(priority: .userInitiated) {
            Self.decodeDownsampled(url: url, maxPixelSize: bucket)
        }.value

        if let image {
            let cost = bucket * bucket * 4
            thumbCache.setObject(image, forKey: cacheKey, cost: cost)
        }
        return image
    }

    /// Evicts any cached images associated with `url` (e.g., when a generation is deleted).
    public func invalidate(url: URL) {
        fullCache.removeObject(forKey: url.path as NSString)
    }

    private static func decodeDownsampled(url: URL, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return NSImage(contentsOf: url)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return NSImage(contentsOf: url)
        }
        return NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
    }
}
