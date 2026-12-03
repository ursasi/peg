import AppKit
import CoreGraphics
import ImageIO

/// Animated GIF support for the shelf's hover preview, plus video extension helpers.
enum GIFFile {
    private final class DecodedGIF {
        let frames: [CGImage]
        let delays: [Double]
        init(frames: [CGImage], delays: [Double]) {
            self.frames = frames
            self.delays = delays
        }
    }

    private static let cache: NSCache<NSString, DecodedGIF> = {
        let c = NSCache<NSString, DecodedGIF>()
        c.countLimit = 4
        return c
    }()

    private static func cacheKey(for url: URL) -> NSString {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(mtime)" as NSString
    }

    /// Loads frames and delays in a single ImageIO pass off the main thread.
    static func loadFrames(_ url: URL, maxPixel: CGFloat = 1400) async -> ([CGImage], [Double]) {
        let key = cacheKey(for: url)
        if let hit = cache.object(forKey: key) {
            return (hit.frames, hit.delays)
        }
        return await Task.detached(priority: .userInitiated) {
            let decoded = decodeSinglePass(url, maxPixel: maxPixel)
            if decoded.frames.count > 1 {
                cache.setObject(decoded, forKey: key)
            }
            return (decoded.frames, decoded.delays)
        }.value
    }

    static func cachedFrames(_ url: URL) -> ([CGImage], [Double]) {
        let key = cacheKey(for: url)
        if let hit = cache.object(forKey: key) { return (hit.frames, hit.delays) }
        let decoded = decodeSinglePass(url, maxPixel: 1400)
        if decoded.frames.count > 1 {
            cache.setObject(decoded, forKey: key)
        }
        return (decoded.frames, decoded.delays)
    }

    private static func decodeSinglePass(_ url: URL, maxPixel: CGFloat) -> DecodedGIF {
        guard isAnimated(url),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return DecodedGIF(frames: [], delays: []) }

        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return DecodedGIF(frames: [], delays: []) }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        var frames: [CGImage] = []
        var delays: [Double] = []
        frames.reserveCapacity(count)
        delays.reserveCapacity(count)

        for index in 0..<count {
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                continue
            }
            frames.append(frame)
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let unclamped = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
            let clamped = gif?[kCGImagePropertyGIFDelayTime] as? Double
            let rawDelay = (unclamped ?? 0) > 0 ? unclamped! : ((clamped ?? 0) > 0 ? clamped! : 0.1)
            delays.append(max(0.03, min(1.5, rawDelay)))
        }
        return DecodedGIF(frames: frames, delays: delays)
    }

    static func isAnimated(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "gif"
    }

    static func isVideo(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "mp4" || ext == "mov"
    }
}
