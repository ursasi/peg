import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Keeps the frozen frame of recent captures so a snip can be reopened later:
/// the whole screen as it looked, plus the selection and the marks, so a region
/// can be re-chosen and the annotations redone instead of starting over.
///
/// The frame is a JPEG (quality 0.9) because these are working copies, not the
/// saved screenshot; keeping 50 of them has to stay a few dozen megabytes.
enum SessionStore {
    struct Shape: Codable {
        var tool: Int
        var red: Double, green: Double, blue: Double
        var lineWidth: Double
        var start: [Double]
        var end: [Double]
        var points: [[Double]]
        var text: String
        var fontSize: Double
        var number: Int?
        var textWidth: Double?
    }

    struct Meta: Codable {
        var createdAt: Date
        var displayID: UInt32
        var selection: [Double]
        var shapes: [Shape]
    }

    struct Entry {
        let base: URL
        let meta: Meta
        var frameURL: URL { base.appendingPathExtension("jpg") }
        var date: Date { meta.createdAt }
    }

    private static let ioQueue = DispatchQueue(label: "com.zhangshuohua.peg.sessions", qos: .utility)

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Peg/sessions", isDirectory: true)
    }

    // MARK: - Writing

    /// Encodes and writes the session off the main thread so finishing a snip
    /// dismisses the overlay instantaneously.
    static func saveAsync(frame: CGImage, displayID: CGDirectDisplayID,
                          selection: CGRect, shapes: [AnnotationShape]) {
        let encodedShapes = shapes.map { shape -> Shape in
            let rgb = shape.color.usingColorSpace(.sRGB) ?? .systemRed
            return Shape(tool: shape.tool.rawValue,
                         red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent,
                         lineWidth: shape.lineWidth,
                         start: [shape.start.x, shape.start.y],
                         end: [shape.end.x, shape.end.y],
                         points: shape.points.map { [$0.x, $0.y] },
                         text: shape.text,
                         fontSize: shape.fontSize,
                         number: shape.number,
                         textWidth: shape.textWidth > 0 ? shape.textWidth : nil)
        }
        let limit = Prefs.sessionLimit
        let targetFolder = folder
        ioQueue.async {
            writeSync(frame: frame, displayID: displayID, selection: selection,
                      shapes: encodedShapes, folder: targetFolder, limit: limit)
        }
    }

    static func save(frame: CGImage, displayID: CGDirectDisplayID,
                     selection: CGRect, shapes: [AnnotationShape]) {
        saveAsync(frame: frame, displayID: displayID, selection: selection, shapes: shapes)
    }

    private static func writeSync(frame: CGImage, displayID: CGDirectDisplayID,
                                  selection: CGRect, shapes: [Shape],
                                  folder: URL, limit: Int) {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)

        let now = Date()
        let name = "session-\(Int(now.timeIntervalSince1970 * 1000))"
        let base = folder.appendingPathComponent(name)
        let meta = Meta(createdAt: now,
                        displayID: displayID,
                        selection: [selection.minX, selection.minY, selection.width, selection.height],
                        shapes: shapes)

        let jpgURL = base.appendingPathExtension("jpg")
        guard let destination = CGImageDestinationCreateWithURL(jpgURL as CFURL,
                                                                UTType.jpeg.identifier as CFString,
                                                                1, nil) else { return }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        CGImageDestinationAddImage(destination, frame, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return }

        guard let data = try? JSONEncoder().encode(meta) else {
            try? manager.removeItem(at: jpgURL)
            return
        }
        try? data.write(to: base.appendingPathExtension("json"), options: .atomic)

        pruneSync(folder: folder, limit: limit)
        DebugLog.log("session saved \(name) shapes=\(shapes.count)")
    }

    /// Newest first. Leftovers without a frame are skipped.
    static func entries() -> [Entry] {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return names
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> Entry? in
                guard let data = try? Data(contentsOf: url),
                      let meta = try? JSONDecoder().decode(Meta.self, from: data) else { return nil }
                let base = url.deletingPathExtension()
                guard manager.fileExists(atPath: base.appendingPathExtension("jpg").path) else { return nil }
                return Entry(base: base, meta: meta)
            }
            .sorted { $0.date > $1.date }
    }

    static func load(_ entry: Entry) -> (CGImage, Meta)? {
        guard let source = CGImageSourceCreateWithURL(entry.frameURL as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return (cg, entry.meta)
    }

    /// Fixed count, oldest first out — avoids parsing every JSON file on disk.
    static func prune() {
        let targetFolder = folder
        let limit = Prefs.sessionLimit
        ioQueue.async {
            pruneSync(folder: targetFolder, limit: limit)
        }
    }

    private static func pruneSync(folder: URL, limit: Int) {
        let manager = FileManager.default
        guard let urls = try? manager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return }

        let jsons = urls.filter { $0.pathExtension == "json" }
        guard jsons.count > limit else { return }

        let sorted = jsons.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if da != db { return da > db }
            return a.lastPathComponent > b.lastPathComponent
        }
        for old in sorted.dropFirst(limit) {
            let base = old.deletingPathExtension()
            try? manager.removeItem(at: old)
            try? manager.removeItem(at: base.appendingPathExtension("jpg"))
        }
        DebugLog.log("session prune kept \(limit) of \(sorted.count)")
    }

    static func shape(from stored: Shape) -> AnnotationShape {
        var shape = AnnotationShape(tool: AnnotationTool(rawValue: stored.tool) ?? .rect,
                                    color: NSColor(srgbRed: stored.red, green: stored.green,
                                                   blue: stored.blue, alpha: 1),
                                    lineWidth: stored.lineWidth)
        shape.start = CGPoint(x: stored.start.first ?? 0, y: stored.start.last ?? 0)
        shape.end = CGPoint(x: stored.end.first ?? 0, y: stored.end.last ?? 0)
        shape.points = stored.points.map { CGPoint(x: $0.first ?? 0, y: $0.last ?? 0) }
        shape.text = stored.text
        shape.fontSize = stored.fontSize
        shape.number = stored.number ?? 1
        if let tw = stored.textWidth, tw > 0 {
            shape.textWidth = tw
        }
        return shape
    }
}
