import AppKit

/// Menu-bar template mark: a crisp outlined capture frame clipped onto a subtle
/// clothesline by a miniature clothespin, matching the App Icon silhouette while
/// staying sharp and balanced alongside native macOS menu bar items.
enum StatusIcon {
    static func make(height: CGFloat = 18) -> NSImage {
        let width: CGFloat = 19
        let size = NSSize(width: width, height: height)
        let image = NSImage(size: size)

        for scale in [2.0, 3.0] as [CGFloat] {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                       pixelsWide: Int((width * scale).rounded()),
                                       pixelsHigh: Int((height * scale).rounded()),
                                       bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .calibratedRGB,
                                       bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = size
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            drawSymbol(in: NSRect(origin: .zero, size: size))
            ctx.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(rep)
        }

        image.isTemplate = true
        return image
    }

    private static func drawSymbol(in bounds: NSRect) {
        let w = bounds.width
        let h = bounds.height
        let midX = w / 2

        NSColor.black.setStroke()
        NSColor.black.setFill()

        // 1. Delicate sagging clothesline cord behind the top of the frame.
        let cord = NSBezierPath()
        cord.move(to: NSPoint(x: 0.75, y: 14.3))
        cord.curve(to: NSPoint(x: w - 0.75, y: 14.3),
                   controlPoint1: NSPoint(x: w * 0.34, y: 12.9),
                   controlPoint2: NSPoint(x: w * 0.66, y: 12.9))
        cord.lineWidth = 1.05
        cord.lineCapStyle = .round
        cord.stroke()

        // 2. Crisp rounded capture frame suspended below the cord.
        let frameRect = NSRect(x: 2.25, y: 1.5, width: w - 4.5, height: 10.6)
        let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 2.3, yRadius: 2.3)
        framePath.lineWidth = 1.45
        framePath.stroke()

        // Clean inner viewfinder ticks (bottom-left and top-right) with generous
        // breathing room away from the clothespin jaws.
        let inner = frameRect.insetBy(dx: 2.6, dy: 2.4)
        let arm: CGFloat = 2.1
        let ticks = NSBezierPath()
        ticks.lineWidth = 1.1
        ticks.lineCapStyle = .round
        ticks.lineJoinStyle = .round
        // Bottom-left
        ticks.move(to: NSPoint(x: inner.minX, y: inner.minY + arm))
        ticks.line(to: NSPoint(x: inner.minX, y: inner.minY))
        ticks.line(to: NSPoint(x: inner.minX + arm, y: inner.minY))
        // Top-right
        ticks.move(to: NSPoint(x: inner.maxX - arm, y: inner.maxY))
        ticks.line(to: NSPoint(x: inner.maxX, y: inner.maxY))
        ticks.line(to: NSPoint(x: inner.maxX, y: inner.maxY - arm))
        ticks.stroke()

        // 3. Clean breathing halo where the clothespin bites the cord & top border.
        let cg = NSGraphicsContext.current?.cgContext
        cg?.setBlendMode(.clear)
        let halo = NSRect(x: midX - 2.35, y: frameRect.maxY - 2.1, width: 4.7, height: 5.5)
        NSBezierPath(roundedRect: halo, xRadius: 1.3, yRadius: 1.3).fill()
        cg?.setBlendMode(.normal)

        // 4. Sculpted miniature clothespin silhouette gripping the cord & card edge.
        let pegTop: CGFloat = h - 0.9
        let pegBot: CGFloat = frameRect.maxY - 1.8
        let peg = NSBezierPath()
        peg.move(to: NSPoint(x: midX - 1.3, y: pegBot))
        peg.line(to: NSPoint(x: midX - 1.95, y: pegTop - 0.95))
        peg.appendArc(withCenter: NSPoint(x: midX - 1.0, y: pegTop - 0.95),
                      radius: 0.95, startAngle: 180, endAngle: 90, clockwise: true)
        peg.line(to: NSPoint(x: midX + 1.0, y: pegTop))
        peg.appendArc(withCenter: NSPoint(x: midX + 1.0, y: pegTop - 0.95),
                      radius: 0.95, startAngle: 90, endAngle: 0, clockwise: true)
        peg.line(to: NSPoint(x: midX + 1.3, y: pegBot))
        peg.close()
        peg.fill()

        // Crisp spring-coil cut right where the clothesline passes through.
        cg?.setBlendMode(.clear)
        NSBezierPath(rect: NSRect(x: midX - 2.1, y: 13.05, width: 4.2, height: 0.85)).fill()
        cg?.setBlendMode(.normal)
    }
}
