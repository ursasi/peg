import CoreGraphics
import Foundation

/// Instant RGB pixel readout under the magnifier.
///
/// Reads directly from the CGImage's backing buffer when the pixel format is
/// standard 8-bit 32bpp (BGRA/RGBA/ARGB/ABGR) — zero startup copy and zero
/// extra RAM — and falls back to a 1×1 bitmap draw for exotic pixel formats.
final class PixelSampler {
    let width: Int
    let height: Int
    let colorSpace: CGColorSpace

    private enum Layout {
        case bgra(premultiplied: Bool)
        case rgba(premultiplied: Bool)
        case argb(premultiplied: Bool)
        case abgr(premultiplied: Bool)
        case fallback(CGImage)
    }

    private let data: Data?
    private let bytesPerRow: Int
    private let layout: Layout

    init?(_ image: CGImage) {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return nil }
        self.width = w
        self.height = h
        self.colorSpace = Rounded.colorSpace(for: image)
        self.bytesPerRow = image.bytesPerRow

        if image.bitsPerComponent == 8,
           image.bitsPerPixel == 32,
           !image.bitmapInfo.contains(.floatComponents),
           let raw = image.dataProvider?.data as Data?,
           raw.count >= h * image.bytesPerRow,
           let detected = Self.detectLayout(bitmapInfo: image.bitmapInfo, alphaInfo: image.alphaInfo) {
            self.data = raw
            self.layout = detected
        } else {
            self.data = nil
            self.layout = .fallback(image)
        }
    }

    private static func detectLayout(bitmapInfo: CGBitmapInfo, alphaInfo: CGImageAlphaInfo) -> Layout? {
        let order = bitmapInfo.intersection(.byteOrderMask)
        let isLittle = order == .byteOrder32Little
        let isBigOrDefault = order == .byteOrder32Big || order.rawValue == 0
        guard isLittle || isBigOrDefault else { return nil }

        switch alphaInfo {
        case .premultipliedFirst:
            return isLittle ? .bgra(premultiplied: true) : .argb(premultiplied: true)
        case .first, .noneSkipFirst:
            return isLittle ? .bgra(premultiplied: false) : .argb(premultiplied: false)
        case .premultipliedLast:
            return isLittle ? .abgr(premultiplied: true) : .rgba(premultiplied: true)
        case .last, .noneSkipLast:
            return isLittle ? .abgr(premultiplied: false) : .rgba(premultiplied: false)
        default:
            return nil
        }
    }

    func rgb(x: Int, y: Int) -> (UInt8, UInt8, UInt8)? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        if case .fallback(let image) = layout {
            return sampleFallback(image, x: x, y: y)
        }
        guard let data else { return nil }
        let offset = y * bytesPerRow + x * 4
        guard offset + 3 < data.count else { return nil }

        return data.withUnsafeBytes { raw -> (UInt8, UInt8, UInt8) in
            let p = raw.bindMemory(to: UInt8.self)
            let b0 = p[offset]
            let b1 = p[offset + 1]
            let b2 = p[offset + 2]
            let b3 = p[offset + 3]

            switch layout {
            case .bgra(let premul):
                return Self.unpremultiply(r: b2, g: b1, b: b0, a: b3, premultiplied: premul)
            case .rgba(let premul):
                return Self.unpremultiply(r: b0, g: b1, b: b2, a: b3, premultiplied: premul)
            case .argb(let premul):
                return Self.unpremultiply(r: b1, g: b2, b: b3, a: b0, premultiplied: premul)
            case .abgr(let premul):
                return Self.unpremultiply(r: b3, g: b2, b: b1, a: b0, premultiplied: premul)
            case .fallback:
                return (0, 0, 0)
            }
        }
    }

    private static func unpremultiply(r: UInt8, g: UInt8, b: UInt8, a: UInt8, premultiplied: Bool) -> (UInt8, UInt8, UInt8) {
        guard premultiplied, a > 0, a < 255 else { return (r, g, b) }
        let ai = Int(a)
        return (
            UInt8(min(255, (Int(r) * 255 + ai / 2) / ai)),
            UInt8(min(255, (Int(g) * 255 + ai / 2) / ai)),
            UInt8(min(255, (Int(b) * 255 + ai / 2) / ai))
        )
    }

    private func sampleFallback(_ image: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8)? {
        guard let crop = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let ctx = CGContext(data: &pixel,
                                  width: 1, height: 1,
                                  bitsPerComponent: 8, bytesPerRow: 4,
                                  space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Self.unpremultiply(r: pixel[0], g: pixel[1], b: pixel[2], a: pixel[3], premultiplied: true)
    }
}
