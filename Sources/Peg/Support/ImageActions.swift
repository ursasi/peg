import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum Clip {
    /// Fast PNG encoding via ImageIO that preserves Display P3 / ICC profiles.
    static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData,
                                                                 UTType.png.identifier as CFString,
                                                                 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func copy(_ image: CGImage) {
        guard let data = pngData(from: image) else { return }
        copy(pngData: data)
    }

    static func copy(pngData: Data) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(pngData, forType: .png)
    }

    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    static func copy(contentsOf url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let ext = url.pathExtension.lowercased()
        // GIFs and videos must go on the pasteboard as file URLs so Finder,
        // mail and chat get the animation/video instead of a single still frame.
        if ext == "gif" || ext == "mp4" || ext == "mov" {
            pasteboard.writeObjects([url as NSURL])
            return
        }
        // PNG files can go straight to `.png` without decoding and re-encoding.
        if ext == "png", let data = try? Data(contentsOf: url) {
            pasteboard.setData(data, forType: .png)
            return
        }
        if let image = NSImage(contentsOf: url) {
            pasteboard.writeObjects([image])
        } else {
            pasteboard.writeObjects([url as NSURL])
        }
    }
}

enum Storage {
    /// Wherever the settings window points, ~/Pictures/Peg by default.
    static var folder: URL { Prefs.ensureFolder() }

    private static let stampLock = NSLock()
    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter
    }()

    static func timestampString(for date: Date = Date()) -> String {
        stampLock.lock()
        defer { stampLock.unlock() }
        return stampFormatter.string(from: date)
    }

    static func uniqueURL(in folder: URL = Storage.folder, extension ext: String) -> URL {
        let base = timestampString()
        var url = folder.appendingPathComponent("Peg \(base).\(ext)")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("Peg \(base)-\(counter).\(ext)")
            counter += 1
        }
        return url
    }

    @discardableResult
    static func save(_ image: CGImage, preEncodedPNG: Data? = nil) -> URL? {
        let format = Prefs.format
        let url = uniqueURL(in: folder, extension: format.fileExtension)

        if format == .png, let pngData = preEncodedPNG {
            do {
                try pngData.write(to: url, options: .atomic)
                return url
            } catch {
                // Fall back to ImageIO write below if atomic write fails.
            }
        }

        let output = Rounded.flattenedForOpaqueFormats(image)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                                               format.utType.identifier as CFString,
                                                               1, nil) else { return nil }
        if format == .jpeg {
            let properties: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: Prefs.quality
            ]
            CGImageDestinationAddImage(destination, output, properties as CFDictionary)
        } else {
            CGImageDestinationAddImage(destination, output, nil)
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return url
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

enum Thumbnailer {
    /// Decoding is the expensive half of both the line and the hover preview —
    /// a 5K capture costs ~190 ms every time it is decoded — so results are
    /// kept, keyed by path, size and modification date.
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 240
        return cache
    }()

    private static func key(_ url: URL, _ maxPixel: Int) -> NSString {
        let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(maxPixel)|\(stamp)" as NSString
    }

    /// Sendable CGImage thumbnail decoder for background tasks crossing to MainActor.
    static func makeCGImage(_ url: URL, maxPixel: Int = 560) -> CGImage? {
        guard let ns = make(url, maxPixel: maxPixel) else { return nil }
        return ns.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func make(_ url: URL, maxPixel: Int = 560) -> NSImage? {
        let cacheKey = key(url, maxPixel)
        if let hit = cache.object(forKey: cacheKey) { return hit }
        let ext = url.pathExtension.lowercased()
        let image: NSImage?
        if ext == "mp4" || ext == "mov" {
            image = decodeVideo(url, maxPixel: maxPixel)
        } else {
            image = decodeImage(url, maxPixel: maxPixel)
        }
        if let image { cache.setObject(image, forKey: cacheKey) }
        return image
    }

    /// Generates a thumbnail directly from an in-memory CGImage without going
    /// back to disk, and warms the URL cache if a saved URL is supplied.
    static func make(from cgImage: CGImage, maxPixel: Int = 560, cacheFor url: URL? = nil) -> NSImage? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let result: CGImage
        let longest = max(width, height)
        if longest <= maxPixel {
            result = cgImage
        } else {
            let scale = CGFloat(maxPixel) / CGFloat(longest)
            let tw = max(1, Int((CGFloat(width) * scale).rounded()))
            let th = max(1, Int((CGFloat(height) * scale).rounded()))
            guard let ctx = CGContext(data: nil,
                                      width: tw,
                                      height: th,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: Rounded.colorSpace(for: cgImage),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: tw, height: th))
            guard let scaled = ctx.makeImage() else { return nil }
            result = scaled
        }

        let ns = NSImage(cgImage: result, size: NSSize(width: result.width, height: result.height))
        if let url {
            cache.setObject(ns, forKey: key(url, maxPixel))
        }
        return ns
    }

    private static func decodeImage(_ url: URL, maxPixel: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: thumb, size: NSSize(width: thumb.width, height: thumb.height))
    }

    private static func decodeVideo(_ url: URL, maxPixel: Int) -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        guard let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
