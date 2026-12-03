import AppKit

/// Renders docs/banner.png for the README.
let outputDirectory = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "docs"
try? FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)

let width = 1280
let height = 400

let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                           pixelsWide: width, pixelsHigh: height,
                           bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false,
                           colorSpaceName: .calibratedRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
let context = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context

let canvas = NSRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
NSGradient(colors: [
    NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.17, alpha: 1),
    NSColor(calibratedRed: 0.15, green: 0.20, blue: 0.30, alpha: 1)
])!.draw(in: canvas, angle: 0)

PegMark.draw(in: NSRect(x: 72, y: 66, width: 268, height: 268))

NSAttributedString(string: "Peg", attributes: [
    .font: NSFont.systemFont(ofSize: 116, weight: .bold),
    .foregroundColor: NSColor.white,
    .kern: -2.5
]).draw(at: NSPoint(x: 380, y: 196))

NSAttributedString(string: "A fast, native screenshot tool for macOS", attributes: [
    .font: NSFont.systemFont(ofSize: 30, weight: .medium),
    .foregroundColor: NSColor.white.withAlphaComponent(0.84)
]).draw(at: NSPoint(x: 384, y: 142))

NSAttributedString(string: "snip · annotate · OCR · pin · clothesline · scroll · GIF / MP4", attributes: [
    .font: NSFont.monospacedSystemFont(ofSize: 18, weight: .regular),
    .foregroundColor: NSColor.white.withAlphaComponent(0.48)
]).draw(at: NSPoint(x: 386, y: 96))

context.flushGraphics()
NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("render failed") }
let path = (outputDirectory as NSString).appendingPathComponent("banner.png")
try png.write(to: URL(fileURLWithPath: path))
print("banner: wrote \(path)")
