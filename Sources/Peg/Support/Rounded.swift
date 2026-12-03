import AppKit
import CoreGraphics

/// Screenshots come out with rounded corners: a few pixels off each corner so a
/// capture does not read as a hard rectangle when it is pasted into a document
/// or a chat. Switchable in settings; JPEG has no alpha, so it gets transparent
/// pixels flattened onto white instead of turning black.
enum Rounded {
    /// Preserves the source image's RGB color space (e.g. Display P3 on Retina
    /// Macs) so screenshots do not wash out to DeviceRGB.
    static func colorSpace(for image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb {
            return space
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Radius in image pixels. Comfortably visible at 2x without eating content.
    static func radius(for image: CGImage) -> CGFloat {
        let short = min(image.width, image.height)
        return max(12, min(28, CGFloat(short) * 0.03))
    }

    static func apply(_ image: CGImage, background: CGColor? = nil) -> CGImage {
        guard Prefs.roundedCorners else { return image }
        let width = image.width
        let height = image.height
        guard width > 2, height > 2 else { return image }
        let space = colorSpace(for: image)
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if let background {
            context.setFillColor(background)
            context.fill(rect)
        }
        context.addPath(CGPath(roundedRect: rect,
                               cornerWidth: radius(for: image),
                               cornerHeight: radius(for: image),
                               transform: nil))
        context.clip()
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    /// A JPEG cannot carry transparency: composite onto opaque white once,
    /// without double-clipping rounded corners if they were already applied.
    static func flattenedForOpaqueFormats(_ image: CGImage) -> CGImage {
        guard Prefs.format == .jpeg else { return image }
        let alpha = image.alphaInfo
        let hasAlpha = alpha != .none && alpha != .noneSkipFirst && alpha != .noneSkipLast
        guard hasAlpha else { return image }

        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return image }
        let space = colorSpace(for: image)
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return image }

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }
}
