import AppKit
import CoreImage

/// Where a shape is being drawn: the on-screen canvas (flipped, points per
/// pixel) or the output bitmap (CG's y-up, one unit per pixel).
struct DrawSpace {
    let scale: CGFloat
    let flipped: Bool
    let height: CGFloat

    func point(_ p: CGPoint) -> CGPoint {
        let x = p.x * scale
        let y = p.y * scale
        return flipped ? CGPoint(x: x, y: y) : CGPoint(x: x, y: height - y)
    }

    func rect(_ r: CGRect) -> CGRect {
        let scaled = r.scaled(by: scale)
        guard !flipped else { return scaled }
        return CGRect(x: scaled.minX,
                      y: height - scaled.maxY,
                      width: scaled.width,
                      height: scaled.height)
    }
}

/// Converts a base image and a list of marks into the final bitmap, and draws
/// the same marks on screen. Shapes live in image pixels; only the space
/// differs.
enum AnnotationRenderer {
    /// Shared GPU-backed CIContext so blur filters do not recompile Metal
    /// pipelines on every invocation.
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    static func makeMosaic(_ image: CGImage, block: Int = 14) -> CGImage? {
        let smallWidth = max(1, image.width / block)
        let smallHeight = max(1, image.height / block)
        let space = Rounded.colorSpace(for: image)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue

        guard let small = CGContext(data: nil, width: smallWidth, height: smallHeight,
                                    bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
        else { return nil }
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        guard let low = small.makeImage() else { return nil }

        guard let big = CGContext(data: nil, width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
        else { return nil }
        big.interpolationQuality = .none
        big.draw(low, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return big.makeImage()
    }

    static func makeBlur(_ image: CGImage, radius: Double = 18) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage else { return nil }
        return ciContext.createCGImage(output, from: input.extent,
                                       format: .RGBA8,
                                       colorSpace: Rounded.colorSpace(for: image))
    }

    static func textAttributes(for shape: AnnotationShape, scale: CGFloat) -> [NSAttributedString.Key: Any] {
        let fontSize = max(8, shape.fontSize * scale)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.42)
        shadow.shadowBlurRadius = max(1, 2 * scale)
        shadow.shadowOffset = NSSize(width: 0, height: -0.5 * scale)
        return [
            .font: font,
            .foregroundColor: shape.color,
            .shadow: shadow
        ]
    }

    static func textBounds(for shape: AnnotationShape, imageSize: CGSize) -> CGRect {
        let font = NSFont.systemFont(ofSize: max(8, shape.fontSize), weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let wrapWidth = shape.textWidth > 0
            ? shape.textWidth
            : max(40, imageSize.width - shape.start.x - 8)
        let measured = (shape.text as NSString).boundingRect(
            with: CGSize(width: wrapWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes)
        return CGRect(x: shape.start.x,
                      y: shape.start.y,
                      width: max(8, min(wrapWidth, ceil(measured.width) + 2)),
                      height: max(shape.fontSize * 1.4, ceil(measured.height) + 2))
    }

    static func draw(_ shape: AnnotationShape,
                     space: DrawSpace,
                     mosaic: CGImage?,
                     blurred: CGImage?,
                     imageSize: CGSize,
                     isPreview: Bool = false) {
        let lineWidth = max(1, shape.lineWidth * space.scale)

        switch shape.tool {
        case .rect, .ellipse:
            let rect = space.rect(shape.rect)
            let path = shape.tool == .rect ? NSBezierPath(rect: rect) : NSBezierPath(ovalIn: rect)
            path.lineWidth = lineWidth
            shape.color.setStroke()
            path.stroke()

        case .arrow:
            drawArrow(from: space.point(shape.start), to: space.point(shape.end),
                      color: shape.color, lineWidth: lineWidth)

        case .pen, .marker:
            guard !shape.points.isEmpty else { return }
            let points = shape.points.map(space.point)
            let path = NSBezierPath()
            path.lineWidth = shape.tool == .marker ? max(lineWidth, 12 * space.scale) : lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            let colour = shape.tool == .marker ? shape.color.withAlphaComponent(0.35) : shape.color
            if points.count == 1 {
                // A click with no drag still leaves a dot with matching opacity.
                let dot = CGRect(x: points[0].x - path.lineWidth / 2,
                                 y: points[0].y - path.lineWidth / 2,
                                 width: path.lineWidth,
                                 height: path.lineWidth)
                colour.setFill()
                NSBezierPath(ovalIn: dot).fill()
                return
            }
            path.move(to: points[0])
            if points.count == 2 {
                path.line(to: points[1])
            } else {
                var from = points[0]
                for index in 1..<(points.count - 1) {
                    let control = points[index]
                    let next = points[index + 1]
                    let middle = CGPoint(x: (control.x + next.x) / 2, y: (control.y + next.y) / 2)
                    let c1 = CGPoint(x: from.x + 2.0 / 3.0 * (control.x - from.x),
                                     y: from.y + 2.0 / 3.0 * (control.y - from.y))
                    let c2 = CGPoint(x: middle.x + 2.0 / 3.0 * (control.x - middle.x),
                                     y: middle.y + 2.0 / 3.0 * (control.y - middle.y))
                    path.curve(to: middle, controlPoint1: c1, controlPoint2: c2)
                    from = middle
                }
                path.line(to: points[points.count - 1])
            }
            colour.setStroke()
            path.stroke()

        case .text:
            guard !shape.text.isEmpty else { return }
            let attributes = textAttributes(for: shape, scale: space.scale)
            let wrapWidth = shape.textWidth > 0
                ? shape.textWidth
                : max(40, imageSize.width - shape.start.x - 8)
            let drawWidth = wrapWidth * space.scale
            let measured = (shape.text as NSString).boundingRect(
                with: CGSize(width: drawWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attributes)
            let box = CGRect(x: shape.start.x,
                             y: shape.start.y,
                             width: wrapWidth,
                             height: (ceil(measured.height) + 2) / max(0.001, space.scale))
            (shape.text as NSString).draw(with: space.rect(box),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading],
                                          attributes: attributes)

        case .number:
            drawNumberBadge(shape, space: space)

        case .mosaic, .blur:
            guard let source = shape.tool == .mosaic ? mosaic : blurred else { return }
            let rawRect = shape.rect
            guard rawRect.width > 0, rawRect.height > 0, imageSize.width > 0, imageSize.height > 0 else { return }

            // Crop only the affected sub-rectangle from the mosaic/blur source
            // instead of blitting the entire 5K image per mark.
            let sx = CGFloat(source.width) / imageSize.width
            let sy = CGFloat(source.height) / imageSize.height
            let sourceBounds = CGRect(x: 0, y: 0, width: CGFloat(source.width), height: CGFloat(source.height))
            let srcCrop = CGRect(x: rawRect.minX * sx,
                                 y: rawRect.minY * sy,
                                 width: rawRect.width * sx,
                                 height: rawRect.height * sy)
                .integral
                .intersection(sourceBounds)
            guard srcCrop.width >= 1, srcCrop.height >= 1,
                  let tile = source.cropping(to: srcCrop) else { return }

            // Align the drawn rect exactly to the cropped pixel bounds so
            // mosaic blocks stay locked to the underlying screen pixels.
            let aligned = CGRect(x: srcCrop.minX / sx,
                                 y: srcCrop.minY / sy,
                                 width: srcCrop.width / sx,
                                 height: srcCrop.height / sy)
            let area = space.rect(rawRect)
            let dest = space.rect(aligned)

            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: area).addClip()
            if let cg = NSGraphicsContext.current?.cgContext {
                cg.interpolationQuality = shape.tool == .mosaic ? .none : .high
                if space.flipped {
                    cg.translateBy(x: 0, y: dest.minY + dest.maxY)
                    cg.scaleBy(x: 1, y: -1)
                    cg.draw(tile, in: dest)
                } else {
                    cg.draw(tile, in: dest)
                }
            }
            NSGraphicsContext.restoreGraphicsState()

            if isPreview {
                shape.color.withAlphaComponent(0.35).setStroke()
                let outline = NSBezierPath(rect: area)
                outline.lineWidth = 1
                outline.stroke()
            }
        }
    }

    private static func drawNumberBadge(_ shape: AnnotationShape, space: DrawSpace) {
        let centre = space.point(shape.start)
        let diameter = shape.numberDiameter * space.scale
        let circleRect = CGRect(x: centre.x - diameter / 2,
                                y: centre.y - diameter / 2,
                                width: diameter,
                                height: diameter)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 4 * space.scale
        shadow.shadowOffset = NSSize(width: 0, height: -1 * space.scale)
        shadow.set()

        shape.color.setFill()
        NSBezierPath(ovalIn: circleRect).fill()
        NSGraphicsContext.restoreGraphicsState()

        let rim = NSBezierPath(ovalIn: circleRect.insetBy(dx: 0.75 * space.scale, dy: 0.75 * space.scale))
        rim.lineWidth = max(1, 1.5 * space.scale)
        NSColor.white.withAlphaComponent(0.92).setStroke()
        rim.stroke()

        let label = "\(shape.number)" as NSString
        let fontSize = diameter * (label.length >= 2 ? 0.48 : 0.56)
        let textColor: NSColor = shape.color == .white || shape.color == .systemYellow ? .black : .white
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: textColor
        ]
        let size = label.size(withAttributes: attrs)
        label.draw(at: CGPoint(x: centre.x - size.width / 2, y: centre.y - size.height / 2),
                   withAttributes: attrs)
    }

    /// Clean tapered arrow with a sharp filled triangular head.
    private static func drawArrow(from start: CGPoint, to end: CGPoint,
                                  color: NSColor, lineWidth: CGFloat) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }
        let angle = atan2(dy, dx)
        let headLength = min(length * 0.48, max(13, lineWidth * 3.8))
        let headHalfWidth = headLength * 0.46
        let shaftEnd = CGPoint(x: end.x - cos(angle) * headLength * 0.72,
                               y: end.y - sin(angle) * headLength * 0.72)

        let shaft = NSBezierPath()
        shaft.lineWidth = lineWidth
        shaft.lineCapStyle = .round
        shaft.move(to: start)
        shaft.line(to: shaftEnd)
        color.setStroke()
        shaft.stroke()

        let perpX = -sin(angle)
        let perpY = cos(angle)
        let baseCenter = CGPoint(x: end.x - cos(angle) * headLength,
                                 y: end.y - sin(angle) * headLength)
        let left = CGPoint(x: baseCenter.x + perpX * headHalfWidth,
                           y: baseCenter.y + perpY * headHalfWidth)
        let right = CGPoint(x: baseCenter.x - perpX * headHalfWidth,
                            y: baseCenter.y - perpY * headHalfWidth)

        let head = NSBezierPath()
        head.move(to: end)
        head.line(to: left)
        head.line(to: shaftEnd)
        head.line(to: right)
        head.close()
        color.setFill()
        head.fill()
    }

    static func flatten(_ base: CGImage, shapes: [AnnotationShape]) -> CGImage? {
        guard !shapes.isEmpty else { return base }
        let width = base.width
        let height = base.height
        let colorSpace = Rounded.colorSpace(for: base)
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        // CG's bitmap origin is bottom-left; drawing the image here puts its
        // top row at the top of the result.
        context.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))

        let space = DrawSpace(scale: 1, flipped: false, height: CGFloat(height))
        let needsMosaic = shapes.contains { $0.tool == .mosaic }
        let needsBlur = shapes.contains { $0.tool == .blur }
        let mosaic = needsMosaic ? makeMosaic(base) : nil
        let blurred = needsBlur ? makeBlur(base) : nil

        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for shape in shapes {
            draw(shape, space: space, mosaic: mosaic, blurred: blurred,
                 imageSize: CGSize(width: width, height: height), isPreview: false)
        }
        NSGraphicsContext.current = previous

        return context.makeImage()
    }
}

extension CGRect {
    func scaled(by factor: CGFloat) -> CGRect {
        CGRect(x: minX * factor, y: minY * factor, width: width * factor, height: height * factor)
    }
}
