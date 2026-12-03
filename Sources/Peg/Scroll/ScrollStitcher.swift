import CoreGraphics
import Foundation

/// Accumulates frames into one tall image.
///
/// Upward chunks are stored in `topChunks` (O(1) append instead of O(N) head
/// insertion into a giant byte array) and `lastProfile` is cached across frames
/// so each frame is blurred and profiled only once.
struct ScrollStitcher {
    enum Update: Equatable {
        case seeded(rows: Int)
        case unchanged
        case appended(rows: Int, total: Int)
        case failed
        case ignored
    }

    private(set) var width = 0
    private(set) var rows = 0
    private(set) var frames = 0

    /// Chunks prepended during upward scroll, stored newest-first (reversed on readout).
    private var topChunks: [(rows: Int, bytes: [UInt8])] = []
    private var topRows = 0
    private var bytes: [UInt8] = []
    private var last: ScrollFrame?
    private var lastProfile: ScrollMatcher.RowProfile?
    private var lastFooter: [UInt8] = []
    private var stickyBottom = -1
    private var viewOffset = 0
    private var reachedLimit = false
    private let maxRows: Int
    private var colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    init(maxRows: Int = 40_000) {
        self.maxRows = maxRows
    }

    var totalHeight: Int {
        let rowBytes = max(1, width * 4)
        let footerRows = stickyBottom > 0 ? lastFooter.count / rowBytes : 0
        return rows + footerRows
    }

    mutating func ingest(_ frame: ScrollFrame) -> Update {
        guard frame.width > 0, frame.height > 0 else { return .ignored }
        if width == 0 {
            width = frame.width
            colorSpace = frame.colorSpace
        }
        guard frame.width == width else { return .ignored }

        guard let previous = last else {
            last = frame
            lastProfile = nil
            bytes = frame.bytes
            rows = frame.height
            frames = 1
            return .seeded(rows: rows)
        }

        let (result, currentProfile) = ScrollMatcher.compareWithProfile(previous, frame, previousProfile: lastProfile)
        switch result {
        case .unchanged:
            last = frame
            if let currentProfile { lastProfile = currentProfile }

        case .advance(let shift, let top, let bottom):
            guard !reachedLimit else { return .ignored }
            if stickyBottom < 0 {
                stickyBottom = bottom
                if bottom > 0, rows > bottom {
                    bytes.removeLast(bottom * width * 4)
                    rows -= bottom
                }
            }
            last = frame
            lastProfile = currentProfile
            if shift > 0 {
                return scrollDown(frame, by: shift, bottom: bottom)
            } else if shift < 0 {
                return scrollUp(frame, by: -shift, top: top, bottom: bottom)
            } else {
                return .unchanged
            }

        case .failed:
            return .failed
        }
        return .unchanged
    }

    private mutating func scrollDown(_ frame: ScrollFrame, by shift: Int, bottom: Int) -> Update {
        viewOffset += shift
        let visible = frame.height - max(0, bottom)
        let overflow = viewOffset + visible - rows
        guard overflow > 0 else { return .unchanged }

        let take = min(overflow, visible)
        let start = visible - take
        guard start >= 0, take > 0, rows + take <= maxRows else {
            reachedLimit = rows + take > maxRows
            return .ignored
        }
        let rowBytes = width * 4
        bytes.append(contentsOf: frame.bytes[(start * rowBytes)..<((start + take) * rowBytes)])
        rows += take
        viewOffset = max(0, rows - visible)
        frames += 1
        if stickyBottom > 0 {
            lastFooter = footerRows(of: frame, count: stickyBottom)
        }
        if rows >= maxRows { reachedLimit = true }
        return .appended(rows: take, total: rows)
    }

    private mutating func scrollUp(_ frame: ScrollFrame, by shift: Int,
                                   top: Int, bottom: Int) -> Update {
        if viewOffset >= shift {
            viewOffset -= shift
            return .unchanged
        }
        let need = shift - viewOffset
        let available = frame.height - top - max(0, bottom)
        let take = min(need, available)
        guard take > 0, rows + take <= maxRows else {
            reachedLimit = take > 0 && rows + take > maxRows
            return .ignored
        }
        let rowBytes = width * 4
        let slice = Array(frame.bytes[(top * rowBytes)..<((top + take) * rowBytes)])
        topChunks.append((rows: take, bytes: slice))
        topRows += take
        rows += take
        viewOffset = 0
        frames += 1
        if rows >= maxRows { reachedLimit = true }
        return .appended(rows: -take, total: rows)
    }

    /// Materialises the stitched bitmap with a single exact-capacity Data allocation.
    func image() -> CGImage? {
        guard width > 0, rows > 0 else { return nil }
        let rowBytes = width * 4
        let footerRows = (stickyBottom > 0 && !lastFooter.isEmpty) ? lastFooter.count / rowBytes : 0
        let total = rows + footerRows
        let expectedBytes = total * rowBytes

        var data = Data(capacity: expectedBytes)
        for chunk in topChunks.reversed() {
            data.append(contentsOf: chunk.bytes)
        }
        data.append(contentsOf: bytes)
        if footerRows > 0 {
            data.append(contentsOf: lastFooter)
        }
        guard data.count >= expectedBytes,
              let provider = CGDataProvider(data: data as CFData)
        else { return nil }

        return CGImage(width: width,
                       height: total,
                       bitsPerComponent: 8,
                       bitsPerPixel: 32,
                       bytesPerRow: rowBytes,
                       space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider,
                       decode: nil,
                       shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    func previewImage(maxWidth: Int = 512, maxHeight: Int = 512) -> CGImage? {
        let rowBytes = width * 4
        let footerRows = stickyBottom > 0 ? lastFooter.count / rowBytes : 0
        let total = rows + footerRows
        guard width > 0, total > 0, maxWidth > 0, maxHeight > 0 else { return nil }

        let scale = min(1, min(Double(maxWidth) / Double(width),
                               Double(maxHeight) / Double(total)))
        let targetWidth = max(1, Int((Double(width) * scale).rounded()))
        let targetHeight = max(1, Int((Double(total) * scale).rounded()))
        var output = [UInt8](repeating: 0, count: targetWidth * targetHeight * 4)

        // Precompute top-chunk row ranges once so each sample row is located quickly.
        let orderedTop = topChunks.reversed()

        for ty in 0..<targetHeight {
            let sourceRow = min(total - 1, ((2 * ty + 1) * total) / (2 * targetHeight))
            let destinationRow = ty * targetWidth * 4

            func copySample(from buffer: [UInt8], localRow: Int) {
                let rowOffset = localRow * rowBytes
                guard rowOffset >= 0, rowOffset + rowBytes <= buffer.count else { return }
                for tx in 0..<targetWidth {
                    let sourceColumn = min(width - 1, ((2 * tx + 1) * width) / (2 * targetWidth))
                    let from = rowOffset + sourceColumn * 4
                    let to = destinationRow + tx * 4
                    output[to] = buffer[from]
                    output[to + 1] = buffer[from + 1]
                    output[to + 2] = buffer[from + 2]
                    output[to + 3] = buffer[from + 3]
                }
            }

            if sourceRow < topRows {
                var remaining = sourceRow
                for chunk in orderedTop {
                    if remaining < chunk.rows {
                        copySample(from: chunk.bytes, localRow: remaining)
                        break
                    }
                    remaining -= chunk.rows
                }
            } else if sourceRow < rows {
                copySample(from: bytes, localRow: sourceRow - topRows)
            } else {
                copySample(from: lastFooter, localRow: sourceRow - rows)
            }
        }

        guard let provider = CGDataProvider(data: Data(output) as CFData) else { return nil }
        return CGImage(width: targetWidth,
                       height: targetHeight,
                       bitsPerComponent: 8,
                       bitsPerPixel: 32,
                       bytesPerRow: targetWidth * 4,
                       space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider,
                       decode: nil,
                       shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    /// Exposed for the headless self test only.
    var flattenedRows: [UInt8] {
        guard !topChunks.isEmpty else { return bytes }
        var out: [UInt8] = []
        out.reserveCapacity(rows * width * 4)
        for chunk in topChunks.reversed() { out.append(contentsOf: chunk.bytes) }
        out.append(contentsOf: bytes)
        return out
    }

    private func footerRows(of frame: ScrollFrame, count: Int) -> [UInt8] {
        guard count > 0, count <= frame.height else { return [] }
        let start = (frame.height - count) * width * 4
        return Array(frame.bytes[start..<(frame.height * width * 4)])
    }
}
