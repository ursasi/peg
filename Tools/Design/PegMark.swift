import AppKit

/// The app mark: a luminous framed capture clipped by a tactile coral-terracotta
/// clothespin onto a delicate clothesline over a deep midnight squircle.
///
/// Drawn in a 1024×1024 design space and scaled proportionally to `rect` so it
/// renders crisply at every size from 16px to 1024px (shared by MakeIcon and
/// MakeBanner).
enum PegMark {
    static func draw(in rect: NSRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        let s = rect.width / 1024
        let o = rect.origin

        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: o.x + x * s, y: o.y + y * s)
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
            NSRect(x: o.x + x * s, y: o.y + y * s, width: w * s, height: h * s)
        }

        NSGraphicsContext.saveGraphicsState()

        // 1. macOS squircle plate (824×824 centered in 1024×1024 canvas).
        let plateRect = box(100, 100, 824, 824)
        let plateRadius = 186 * s
        let plate = NSBezierPath(roundedRect: plateRect, xRadius: plateRadius, yRadius: plateRadius)

        // Subtle outer drop shadow (visible on light backgrounds / banner).
        NSGraphicsContext.saveGraphicsState()
        let plateShadow = NSShadow()
        plateShadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
        plateShadow.shadowBlurRadius = 28 * s
        plateShadow.shadowOffset = NSSize(width: 0, height: -10 * s)
        plateShadow.set()
        NSColor(calibratedRed: 0.09, green: 0.12, blue: 0.20, alpha: 1).setFill()
        plate.fill()
        NSGraphicsContext.restoreGraphicsState()

        plate.addClip()

        // Deep midnight-indigo base gradient.
        NSGradient(colors: [
            NSColor(calibratedRed: 0.17, green: 0.22, blue: 0.34, alpha: 1),
            NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 1)
        ])!.draw(in: plateRect, angle: -90)

        // Soft studio glow behind the suspended card.
        if let glow = NSGradient(colors: [
            NSColor(calibratedRed: 0.36, green: 0.56, blue: 0.94, alpha: 0.28),
            NSColor(calibratedRed: 0.20, green: 0.30, blue: 0.52, alpha: 0.0)
        ]) {
            glow.draw(fromCenter: pt(512, 540), radius: 0,
                      toCenter: pt(512, 540), radius: 440 * s,
                      options: [])
        }

        // 2. Delicate sagging clothesline cord spanning the upper plate.
        let cord = NSBezierPath()
        cord.move(to: pt(70, 826))
        cord.curve(to: pt(954, 826),
                   controlPoint1: pt(340, 744),
                   controlPoint2: pt(684, 744))
        cord.lineCapStyle = .round

        // Cord shadow
        NSGraphicsContext.saveGraphicsState()
        let cordShadow = NSShadow()
        cordShadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        cordShadow.shadowBlurRadius = 10 * s
        cordShadow.shadowOffset = NSSize(width: 0, height: -6 * s)
        cordShadow.set()
        cord.lineWidth = 14 * s
        NSColor(calibratedWhite: 0.72, alpha: 0.75).setStroke()
        cord.stroke()
        NSGraphicsContext.restoreGraphicsState()

        // Metallic highlight pass along the cord
        if let cordHi = cord.copy() as? NSBezierPath {
            cordHi.transform(using: AffineTransform(translationByX: 0, byY: 2.5 * s))
            cordHi.lineWidth = 4.5 * s
            NSColor.white.withAlphaComponent(0.65).setStroke()
            cordHi.stroke()
        }

        // 3. Suspended photo / capture card (tilted gently -3.5° around the peg).
        NSGraphicsContext.saveGraphicsState()
        let pivot = pt(512, 765)
        let tilt = NSAffineTransform()
        tilt.translateX(by: pivot.x, yBy: pivot.y)
        tilt.rotate(byDegrees: -3.2)
        tilt.translateX(by: -pivot.x, yBy: -pivot.y)
        tilt.concat()

        let cardRect = box(228, 198, 568, 542)
        let cardRadius = 46 * s
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: cardRadius, yRadius: cardRadius)

        // Realistic soft elevation shadow under the paper frame.
        NSGraphicsContext.saveGraphicsState()
        let cardShadow = NSShadow()
        cardShadow.shadowColor = NSColor.black.withAlphaComponent(0.52)
        cardShadow.shadowBlurRadius = 56 * s
        cardShadow.shadowOffset = NSSize(width: 0, height: -24 * s)
        cardShadow.set()
        NSColor(calibratedWhite: 0.98, alpha: 1).setFill()
        cardPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        // Warm off-white archival paper sheen.
        NSGraphicsContext.saveGraphicsState()
        cardPath.addClip()
        NSGradient(colors: [
            NSColor(calibratedWhite: 1.0, alpha: 1),
            NSColor(calibratedRed: 0.94, green: 0.95, blue: 0.97, alpha: 1)
        ])!.draw(in: cardRect, angle: -90)
        NSGraphicsContext.restoreGraphicsState()

        // Inner vibrant capture screen inside the paper mat.
        let matInset: CGFloat = 34
        let photoRect = box(228 + matInset, 198 + matInset,
                            568 - matInset * 2, 542 - matInset * 2)
        let photoRadius = 26 * s
        let photoPath = NSBezierPath(roundedRect: photoRect, xRadius: photoRadius, yRadius: photoRadius)

        NSGraphicsContext.saveGraphicsState()
        photoPath.addClip()

        // Vibrant macOS twilight-azure gradient inside the captured screen.
        NSGradient(colors: [
            NSColor(calibratedRed: 0.22, green: 0.58, blue: 0.98, alpha: 1),
            NSColor(calibratedRed: 0.24, green: 0.38, blue: 0.88, alpha: 1),
            NSColor(calibratedRed: 0.36, green: 0.24, blue: 0.72, alpha: 1)
        ])!.draw(in: photoRect, angle: -55)

        // Soft luminous horizon wave inside the capture preview.
        let wave = NSBezierPath()
        wave.move(to: pt(240, 210))
        wave.line(to: pt(240, 410))
        wave.curve(to: pt(780, 465),
                   controlPoint1: pt(410, 495),
                   controlPoint2: pt(580, 350))
        wave.line(to: pt(780, 210))
        wave.close()
        NSGradient(colors: [
            NSColor(calibratedRed: 0.45, green: 0.85, blue: 1.0, alpha: 0.42),
            NSColor(calibratedRed: 0.16, green: 0.22, blue: 0.56, alpha: 0.55)
        ])!.draw(in: wave, angle: -85)

        // Subtle glowing sun / orb in upper right of the capture.
        if let orb = NSGradient(colors: [
            NSColor(calibratedRed: 1.0, green: 0.95, blue: 0.82, alpha: 0.85),
            NSColor(calibratedRed: 1.0, green: 0.82, blue: 0.65, alpha: 0.0)
        ]) {
            orb.draw(fromCenter: pt(655, 580), radius: 0,
                     toCenter: pt(655, 580), radius: 135 * s, options: [])
        }

        // Crisp white viewfinder crop corners inside the capture preview.
        let cropRect = box(316, 286, 392, 366)
        let arm = 58 * s
        let ticks = NSBezierPath()
        ticks.lineWidth = 14 * s
        ticks.lineCapStyle = .round
        ticks.lineJoinStyle = .round
        let corners: [(NSPoint, CGFloat, CGFloat)] = [
            (NSPoint(x: cropRect.minX, y: cropRect.minY), 1, 1),
            (NSPoint(x: cropRect.maxX, y: cropRect.minY), -1, 1),
            (NSPoint(x: cropRect.minX, y: cropRect.maxY), 1, -1),
            (NSPoint(x: cropRect.maxX, y: cropRect.maxY), -1, -1)
        ]
        for (c, dx, dy) in corners {
            ticks.move(to: NSPoint(x: c.x + dx * arm, y: c.y))
            ticks.line(to: c)
            ticks.line(to: NSPoint(x: c.x, y: c.y + dy * arm))
        }
        NSColor.white.withAlphaComponent(0.92).setStroke()
        ticks.stroke()

        // Inner subtle photo border.
        NSColor.black.withAlphaComponent(0.14).setStroke()
        photoPath.lineWidth = 3 * s
        photoPath.stroke()
        NSGraphicsContext.restoreGraphicsState()

        // 4. Tactile coral-terracotta clothespin gripping the cord & paper edge.
        let pegTopY: CGFloat = 890
        let pegBotY: CGFloat = 668
        let topHalfW: CGFloat = 62
        let botHalfW: CGFloat = 44
        let pegCorner: CGFloat = 24 * s

        let pegBody = NSBezierPath()
        pegBody.move(to: pt(512 - botHalfW, pegBotY))
        pegBody.line(to: pt(512 - topHalfW, pegTopY - 24))
        pegBody.appendArc(withCenter: pt(512 - topHalfW + 24, pegTopY - 24),
                          radius: pegCorner, startAngle: 180, endAngle: 90, clockwise: true)
        pegBody.line(to: pt(512 + topHalfW - 24, pegTopY))
        pegBody.appendArc(withCenter: pt(512 + topHalfW - 24, pegTopY - 24),
                          radius: pegCorner, startAngle: 90, endAngle: 0, clockwise: true)
        pegBody.line(to: pt(512 + botHalfW, pegBotY))
        pegBody.close()

        // Contact shadow cast by the clothespin onto the paper & cord.
        NSGraphicsContext.saveGraphicsState()
        let pegShadow = NSShadow()
        pegShadow.shadowColor = NSColor.black.withAlphaComponent(0.42)
        pegShadow.shadowBlurRadius = 24 * s
        pegShadow.shadowOffset = NSSize(width: 4 * s, height: -14 * s)
        pegShadow.set()
        NSColor(calibratedRed: 0.95, green: 0.36, blue: 0.28, alpha: 1).setFill()
        pegBody.fill()
        NSGraphicsContext.restoreGraphicsState()

        // Rich dimensional coral-vermilion clothespin shading.
        NSGraphicsContext.saveGraphicsState()
        pegBody.addClip()
        NSGradient(colors: [
            NSColor(calibratedRed: 1.00, green: 0.48, blue: 0.38, alpha: 1),
            NSColor(calibratedRed: 0.92, green: 0.28, blue: 0.24, alpha: 1),
            NSColor(calibratedRed: 0.72, green: 0.16, blue: 0.17, alpha: 1)
        ])!.draw(in: box(512 - topHalfW, pegBotY, topHalfW * 2, pegTopY - pegBotY), angle: -90)

        // Subtle left-to-right cylindrical highlight so the peg feels sculpted.
        NSGradient(colors: [
            NSColor.white.withAlphaComponent(0.26),
            NSColor.white.withAlphaComponent(0.0),
            NSColor.black.withAlphaComponent(0.18)
        ])!.draw(in: box(512 - topHalfW, pegBotY, topHalfW * 2, pegTopY - pegBotY), angle: 0)

        // Subtle dark center slit between the two wooden/coral prongs.
        NSColor.black.withAlphaComponent(0.24).setFill()
        NSBezierPath(roundedRect: box(506, pegBotY, 12, 125), xRadius: 6 * s, yRadius: 6 * s).fill()
        NSGraphicsContext.restoreGraphicsState()

        // Brushed-steel spring coil band right where the cord crosses the peg.
        let coilRect = box(512 - 58, 756, 116, 36)
        let coilPath = NSBezierPath(roundedRect: coilRect, xRadius: 16 * s, yRadius: 16 * s)
        NSGraphicsContext.saveGraphicsState()
        let coilShadow = NSShadow()
        coilShadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
        coilShadow.shadowBlurRadius = 10 * s
        coilShadow.shadowOffset = NSSize(width: 0, height: -5 * s)
        coilShadow.set()
        NSColor(calibratedWhite: 0.85, alpha: 1).setFill()
        coilPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        coilPath.addClip()
        NSGradient(colors: [
            NSColor(calibratedWhite: 0.96, alpha: 1),
            NSColor(calibratedWhite: 0.76, alpha: 1),
            NSColor(calibratedWhite: 0.56, alpha: 1)
        ])!.draw(in: coilRect, angle: -90)
        NSGraphicsContext.restoreGraphicsState()

        // Fine twin wire grooves across the steel coil.
        NSColor.black.withAlphaComponent(0.28).setStroke()
        for gy in [767.0, 781.0] {
            let wire = NSBezierPath()
            wire.move(to: pt(512 - 54, gy))
            wire.line(to: pt(512 + 54, gy))
            wire.lineWidth = 3 * s
            wire.stroke()
        }

        // Crisp subtle rim around peg top edge.
        NSColor.white.withAlphaComponent(0.28).setStroke()
        pegBody.lineWidth = 2.5 * s
        pegBody.stroke()

        NSGraphicsContext.restoreGraphicsState() // end tilt

        // 5. Subtle macOS inner glass rim on the outer squircle.
        let innerRim = NSBezierPath(roundedRect: plateRect.insetBy(dx: 3 * s, dy: 3 * s),
                                    xRadius: plateRadius - 2 * s, yRadius: plateRadius - 2 * s)
        innerRim.lineWidth = 4 * s
        NSColor.white.withAlphaComponent(0.14).setStroke()
        innerRim.stroke()

        NSGraphicsContext.restoreGraphicsState()
    }
}
