import AppKit

/// Writes AppIcon.icns next to the app bundle's Resources. The mark is drawn
/// from code (Tools/Design/PegMark.swift) so the repo stays free of binaries.
let outputDirectory = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/icon"
let fileManager = FileManager.default
let iconset = (outputDirectory as NSString).appendingPathComponent("AppIcon.iconset")
try? fileManager.removeItem(atPath: iconset)
try fileManager.createDirectory(atPath: iconset, withIntermediateDirectories: true)

// Render master 1024×1024 once and downsample crisply for every icon variant.
let master = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                              isPlanar: false, colorSpaceName: .calibratedRGB,
                              bytesPerRow: 0, bitsPerPixel: 0)!
master.size = NSSize(width: 1024, height: 1024)
let masterCtx = NSGraphicsContext(bitmapImageRep: master)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = masterCtx
PegMark.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
masterCtx.flushGraphics()
NSGraphicsContext.restoreGraphicsState()

guard let masterCG = master.cgImage else {
    fputs("icon: failed to rasterize master\n", stderr)
    exit(1)
}

let variants: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024)
]

for (name, pixels) in variants {
    guard let scaled = CGContext(data: nil, width: pixels, height: pixels,
                                 bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { continue }
    scaled.interpolationQuality = .high
    scaled.draw(masterCG, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    guard let outCG = scaled.makeImage() else { continue }
    let rep = NSBitmapImageRep(cgImage: outCG)
    guard let png = rep.representation(using: .png, properties: [:]) else { continue }
    try png.write(to: URL(fileURLWithPath: (iconset as NSString).appendingPathComponent("\(name).png")))
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset, "-o",
                     (outputDirectory as NSString).appendingPathComponent("AppIcon.icns")]
try process.run()
process.waitUntilExit()
try? fileManager.removeItem(atPath: iconset)
print(process.terminationStatus == 0 ? "icon: wrote AppIcon.icns" : "icon: iconutil failed")
