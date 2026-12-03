import AppKit
import CoreGraphics

/// Finds the window under the pointer so a snip can lock onto it with a click.
///
/// Only window *frames* are needed, which CGWindowList hands out without asking
/// for anything beyond the screen recording grant we already hold.
///
/// Because the screen is frozen for the duration of a snip, we snapshot the
/// window list ONCE at capture time instead of making a WindowServer IPC call
/// on every mouse-move event.
struct WindowSnapshot {
    private let rects: [CGRect]      // in CG global coordinates (top-left of primary screen)
    private let mainHeight: CGFloat

    init(includeSelf: Bool) {
        self.mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let myPID = ProcessInfo.processInfo.processIdentifier
        let floatingLayer = Int(CGWindowLevelForKey(.floatingWindow))
        let shelfLayer = Int(NSWindow.Level.statusBar.rawValue) - 2

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            self.rects = []
            return
        }

        var collected: [CGRect] = []
        collected.reserveCapacity(list.count)
        for entry in list {
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                  let alpha = entry[kCGWindowAlpha as String] as? Double, alpha > 0.15,
                  let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  rect.width >= 24, rect.height >= 24
            else { continue }

            let ownerPID = (entry[kCGWindowOwnerPID as String] as? Int32) ?? -1
            if ownerPID == myPID {
                // Exclude Peg's own windows unless `includeSelf` is active.
                guard includeSelf else { continue }
                // Allow Peg's normal windows, floating pins, and clothesline;
                // never snap to screenSaver overlays.
                guard layer == 0 || layer == floatingLayer || layer == shelfLayer else { continue }
            } else {
                guard layer == 0 else { continue }
            }
            collected.append(rect)
        }
        self.rects = collected
    }

    /// Bounds of the topmost matching window under `point`, in that screen's
    /// own top-left-origin points.
    func windowRect(atLocalPoint point: CGPoint, on screen: NSScreen) -> CGRect? {
        let height = mainHeight > 0 ? mainHeight : screen.frame.height
        let cgPoint = CGPoint(x: screen.frame.minX + point.x,
                              y: (height - screen.frame.maxY) + point.y)
        for rect in rects where rect.contains(cgPoint) {
            let local = CGRect(x: rect.minX - screen.frame.minX,
                               y: rect.minY - (height - screen.frame.maxY),
                               width: rect.width,
                               height: rect.height)
            let clipped = local.intersection(CGRect(origin: .zero, size: screen.frame.size))
            if !clipped.isNull, clipped.width >= 8, clipped.height >= 8 {
                return clipped
            }
        }
        return nil
    }
}

enum WindowFinder {
    static func snapshot(includeSelf: Bool = false) -> WindowSnapshot {
        WindowSnapshot(includeSelf: includeSelf)
    }

    static func windowRect(atLocalPoint point: CGPoint, on screen: NSScreen, includeSelf: Bool = false) -> CGRect? {
        WindowSnapshot(includeSelf: includeSelf).windowRect(atLocalPoint: point, on: screen)
    }
}
