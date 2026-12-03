import CoreGraphics

/// One captured frame of the scrolling region: RGBA8, row 0 = top row.
struct ScrollFrame {
    let width: Int
    let height: Int
    let bytes: [UInt8]
    let colorSpace: CGColorSpace

    init(width: Int, height: Int, bytes: [UInt8],
         colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()) {
        self.width = width
        self.height = height
        self.bytes = bytes
        self.colorSpace = colorSpace
    }

    init?(image: CGImage) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let space = Rounded.colorSpace(for: image)

        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(data: base,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * 4,
                                          space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            return true
        }
        guard ok else { return nil }

        self.width = width
        self.height = height
        self.bytes = buffer
        self.colorSpace = space
    }
}

extension ScrollFrame {
    /// (1, 2, 1) vertical blur using unsafe pointer loops so ProMotion /
    /// browser sub-pixel scrolling aligns cleanly without slow array checks.
    func blurredVertically() -> ScrollFrame {
        guard height > 2 else { return self }
        var output = bytes
        let rowBytes = width * 4
        bytes.withUnsafeBufferPointer { srcBuf in
            output.withUnsafeMutableBufferPointer { dstBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                for y in 1..<(height - 1) {
                    let above = src.advanced(by: (y - 1) * rowBytes)
                    let here = src.advanced(by: y * rowBytes)
                    let below = src.advanced(by: (y + 1) * rowBytes)
                    let out = dst.advanced(by: y * rowBytes)
                    for i in 0..<rowBytes {
                        let value = (Int(above[i]) + (Int(here[i]) << 1) + Int(below[i])) >> 2
                        out[i] = UInt8(value)
                    }
                }
            }
        }
        return ScrollFrame(width: width, height: height, bytes: output, colorSpace: colorSpace)
    }
}

enum ScrollMatch: Equatable {
    case unchanged
    case advance(rows: Int, stickyTop: Int, stickyBottom: Int)
    case failed
}

/// Finds how far the content moved between two frames via per-row brightness
/// fingerprints aligned over every plausible vertical shift.
enum ScrollMatcher {
    private static let samples = 16
    private static let acceptCost = 0.03

    /// Cached per-row fingerprint of a frame (computed once per frame from its
    /// vertically-blurred copy so consecutive comparisons reuse `previous`).
    struct RowProfile {
        let width: Int
        let height: Int
        let stride: Int
        let values: [Float]

        init(_ rawFrame: ScrollFrame, samples: Int = ScrollMatcher.samples) {
            let frame = rawFrame.blurredVertically()
            let width = frame.width
            let height = frame.height
            let stride = samples + 4
            var values = [Float](repeating: 0, count: height * stride)

            let margin = max(1, width / 16)
            let span = max(1, width - margin * 2)
            var columns = [Int](repeating: 0, count: samples)
            for i in 0..<samples {
                columns[i] = min(width - 1, margin + i * (span - 1) / max(1, samples - 1))
            }

            frame.bytes.withUnsafeBufferPointer { bytesBuf in
                values.withUnsafeMutableBufferPointer { valBuf in
                    guard let src = bytesBuf.baseAddress, let dst = valBuf.baseAddress else { return }
                    let rowBytes = width * 4
                    let invWidth255 = Float(255.0 / Double(max(1, width)))

                    for y in 0..<height {
                        let rowPtr = src.advanced(by: y * rowBytes)
                        var sum: Float = 0
                        var sumSquares: Float = 0
                        var ink: Float = 0
                        var count: Float = 0
                        var firstInk = -1

                        var x = 0
                        while x < width {
                            let idx = x << 2
                            let luma = Float(rowPtr[idx]) * 0.299
                                + Float(rowPtr[idx + 1]) * 0.587
                                + Float(rowPtr[idx + 2]) * 0.114
                            sum += luma
                            sumSquares += luma * luma
                            if luma < 128 {
                                ink += 1
                                if firstInk < 0 { firstInk = x }
                            }
                            count += 1
                            x += 2
                        }
                        let invCount = count > 0 ? 1.0 / count : 0
                        let mean = sum * invCount
                        let variance = max(0, sumSquares * invCount - mean * mean)

                        let out = dst.advanced(by: y * stride)
                        out[0] = mean
                        out[1] = min(255, variance.squareRoot() * 2)
                        out[2] = ink * invCount * 255
                        out[3] = firstInk >= 0 ? min(255, Float(firstInk) * invWidth255) : 255

                        for i in 0..<samples {
                            let idx = columns[i] << 2
                            let luma = Float(rowPtr[idx]) * 0.299
                                + Float(rowPtr[idx + 1]) * 0.587
                                + Float(rowPtr[idx + 2]) * 0.114
                            out[4 + i] = luma - mean
                        }
                    }
                }
            }

            self.width = width
            self.height = height
            self.stride = stride
            self.values = values
        }
    }

    static func compare(_ previous: ScrollFrame, _ current: ScrollFrame) -> ScrollMatch {
        compareWithProfile(previous, current, previousProfile: nil).match
    }

    static func compareWithProfile(_ previous: ScrollFrame,
                                   _ current: ScrollFrame,
                                   previousProfile: RowProfile?) -> (match: ScrollMatch, currentProfile: RowProfile?) {
        if framesIdentical(previous, current) {
            return (.unchanged, previousProfile)
        }

        let top = stickyRun(previous, current, fromTop: true)
        let bottom = stickyRun(previous, current, fromTop: false)
        let body = min(previous.height, current.height) - top - bottom
        guard body >= 48 else { return (.failed, nil) }

        let minOverlap = max(48, body / 12)
        let limit = body - minOverlap
        guard limit >= 6 else { return (.failed, nil) }

        let a = previousProfile ?? RowProfile(previous, samples: samples)
        let b = RowProfile(current, samples: samples)
        guard a.height == b.height, a.stride == b.stride else { return (.failed, b) }

        var coarse: [(shift: Int, cost: Double)] = []
        coarse.reserveCapacity(limit * 2 + 1)
        for shift in -limit...limit {
            coarse.append((shift, cost(a, b, shift: shift, top: top, bottom: bottom, step: 3)))
        }
        guard let best = coarse.min(by: { $0.cost < $1.cost }) else { return (.failed, b) }

        let zeroCost = cost(a, b, shift: 0, top: top, bottom: bottom, step: 1)

        var winner = best
        for shift in max(-limit, best.shift - 4)...min(limit, best.shift + 4) {
            let value = cost(a, b, shift: shift, top: top, bottom: bottom, step: 1)
            if value < winner.cost { winner = (shift, value) }
        }
        guard winner.shift != 0 else { return (.unchanged, b) }
        guard winner.cost <= acceptCost else {
            return (zeroCost <= acceptCost ? .unchanged : .failed, b)
        }
        if zeroCost <= winner.cost * 1.6 + 0.0005 { return (.unchanged, b) }

        let rivals = coarse.filter {
            abs($0.shift - winner.shift) > 12 && $0.cost <= winner.cost + 0.004
        }
        if !rivals.isEmpty {
            for rival in rivals.prefix(4) {
                let value = cost(a, b, shift: rival.shift, top: top, bottom: bottom, step: 1)
                if value <= winner.cost + 0.004 { return (.failed, b) }
            }
        }

        return (.advance(rows: winner.shift, stickyTop: top, stickyBottom: bottom), b)
    }

    private static func framesIdentical(_ a: ScrollFrame, _ b: ScrollFrame) -> Bool {
        guard a.width == b.width, a.height == b.height, a.bytes.count == b.bytes.count else { return false }
        let count = a.bytes.count
        guard count > 0 else { return true }
        // Fast strided probe rejects moving frames in nanoseconds before a full scan.
        let strideStep = max(1, count / 64)
        var i = 0
        while i < count {
            if a.bytes[i] != b.bytes[i] { return false }
            i += strideStep
        }
        return a.bytes == b.bytes
    }

    private static func cost(_ a: RowProfile, _ b: RowProfile, shift: Int,
                             top: Int, bottom: Int, step: Int) -> Double {
        let first = max(top, -shift)
        let last = min(a.height - bottom - shift, b.height - bottom)
        guard last > first else { return 1 }

        let stride = a.stride
        var total: Double = 0
        var rows = 0
        a.values.withUnsafeBufferPointer { aBuf in
            b.values.withUnsafeBufferPointer { bBuf in
                guard let aPtr = aBuf.baseAddress, let bPtr = bBuf.baseAddress else { return }
                var row = first
                while row < last {
                    let ai = (row + shift) * stride
                    let bi = row * stride
                    var rowCost: Float = 0
                    for k in 0..<stride {
                        let d = aPtr[ai + k] - bPtr[bi + k]
                        rowCost += d * d
                    }
                    total += Double(rowCost)
                    rows += 1
                    row += step
                }
            }
        }
        guard rows > 0 else { return 1 }
        return total / (Double(rows) * Double(stride) * 65_025.0)
    }

    static func diagnose(_ rawPrevious: ScrollFrame, _ rawCurrent: ScrollFrame) -> String {
        guard rawPrevious.width == rawCurrent.width, rawPrevious.height == rawCurrent.height else {
            return "size mismatch"
        }
        let top = stickyRun(rawPrevious, rawCurrent, fromTop: true)
        let bottom = stickyRun(rawPrevious, rawCurrent, fromTop: false)
        let body = rawPrevious.height - top - bottom
        guard body >= 48 else { return "body too small top=\(top) bottom=\(bottom)" }

        let a = RowProfile(rawPrevious, samples: samples)
        let b = RowProfile(rawCurrent, samples: samples)
        let limit = body - max(48, body / 12)
        guard limit >= 6 else { return "no room to scroll" }

        var ranked: [(Int, Double)] = []
        for shift in -limit...limit {
            ranked.append((shift, cost(a, b, shift: shift, top: top, bottom: bottom, step: 3)))
        }
        ranked.sort { $0.1 < $1.1 }
        let head = ranked.prefix(5).map { "\($0.0):" + String(format: "%.3f", $0.1) }.joined(separator: " ")
        let zero = cost(a, b, shift: 0, top: top, bottom: bottom, step: 1)
        return "top=\(top) bottom=\(bottom) limit=\(limit) still=" + String(format: "%.3f", zero)
            + " best=[\(head)] -> " + "\(compare(rawPrevious, rawCurrent))"
    }

    private static func stickyRun(_ a: ScrollFrame, _ b: ScrollFrame, fromTop: Bool) -> Int {
        let limit = min(a.height, b.height) / 4
        var count = 0
        while count < limit {
            let row = fromTop ? count : a.height - 1 - count
            if rowDistance(a, b, row: row, columns: 32) > 0.8 { break }
            count += 1
        }
        return count >= 4 ? count : 0
    }

    private static func rowDistance(_ a: ScrollFrame, _ b: ScrollFrame, row: Int, columns: Int) -> Double {
        guard row >= 0, row < a.height, row < b.height else { return 255 }
        let width = a.width
        let margin = max(1, width / 12)
        let span = max(1, width - margin * 2)
        var total = 0.0
        for column in 0..<columns {
            let x = min(width - 1, margin + column * (span - 1) / max(1, columns - 1))
            total += abs(luma(a, row: row, x: x) - luma(b, row: row, x: x))
        }
        return total / Double(columns)
    }

    private static func luma(_ frame: ScrollFrame, row: Int, x: Int) -> Double {
        let index = (row * frame.width + x) * 4
        return Double(frame.bytes[index]) * 0.299
            + Double(frame.bytes[index + 1]) * 0.587
            + Double(frame.bytes[index + 2]) * 0.114
    }
}
