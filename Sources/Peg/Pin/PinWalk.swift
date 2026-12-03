import AppKit
import CoreGraphics
import ImageIO

/// One continuous walk for the pin shortcut: the most recent copies first, then
/// the shots on disk that were never copied, newest first, looping at the end.
@MainActor
final class PinWalk {
    static let shared = PinWalk()

    enum Item {
        case image(Data)
        case text(String)
        case file(URL)
    }

    private var items: [Item] = []
    private var builtAt = Date.distantPast
    private var cursor = 0
    private var lastUsed = Date.distantPast

    private let lifetime: TimeInterval = 2
    private let restartAfter: TimeInterval = 12

    func next() -> Item? {
        if Date().timeIntervalSince(lastUsed) > restartAfter { cursor = 0 }
        lastUsed = Date()

        if Date().timeIntervalSince(builtAt) > lifetime || items.isEmpty {
            rebuild()
        }
        guard !items.isEmpty else { return nil }
        let item = items[min(cursor, items.count - 1)]
        cursor = (cursor + 1) % items.count
        DebugLog.log("pinwalk \(cursor)/\(items.count) -> \(PinWalk.describe(item))")
        return item
    }

    func reset() {
        cursor = 0
        lastUsed = .distantPast
        builtAt = .distantPast
    }

    private func rebuild() {
        struct Candidate {
            let date: Date
            let item: Item
        }

        var candidates: [Candidate] = []
        var clipboardShots: [(date: Date, size: CGSize)] = []

        for entry in ClipboardHistory.shared.entries {
            switch entry.content {
            case .image(let data):
                candidates.append(Candidate(date: entry.date, item: .image(data)))
                if let size = entry.pixelSize { clipboardShots.append((entry.date, size)) }
            case .text(let text):
                candidates.append(Candidate(date: entry.date, item: .text(text)))
            }
        }

        let now = Date()
        // Only inspect image dimensions for files written within the last 120s
        // instead of opening every historical screenshot on disk.
        for url in HistoryStore.files() where !GIFFile.isVideo(url) {
            let written = modificationDate(of: url)
            if !clipboardShots.isEmpty,
               now.timeIntervalSince(written) < 120,
               isAlreadyOnClipboard(written: written, size: pixelSize(of: url), in: clipboardShots) {
                continue
            }
            candidates.append(Candidate(date: written, item: .file(url)))
        }

        candidates.sort { $0.date > $1.date }
        items = candidates.map(\.item)
        builtAt = now
    }

    private static func describe(_ item: Item) -> String {
        switch item {
        case .image(let data): return "image(\(data.count) bytes)"
        case .text(let text): return "text(\(text.prefix(24)))"
        case .file(let url): return "file(\(url.lastPathComponent))"
        }
    }

    private func modificationDate(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
    }

    private func isAlreadyOnClipboard(written: Date,
                                      size: CGSize?,
                                      in shots: [(date: Date, size: CGSize)]) -> Bool {
        guard let size else { return false }
        return shots.contains { shot in
            abs(shot.date.timeIntervalSince(written)) < 5 && shot.size == size
        }
    }

    private func pixelSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: width, height: height)
    }
}
