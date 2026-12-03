import AppKit

/// Hover preview: the shot, enlarged, next to the card it belongs to.
@MainActor
final class PreviewPanel {
    static let shared = PreviewPanel()

    /// Room around the picture for the drop shadow.
    static let padding: CGFloat = 12

    private var panel: NSPanel?
    private var content: PreviewContentView?
    private var hideWork: DispatchWorkItem?
    private var generation = 0

    func show(_ image: NSImage, url: URL, near rect: CGRect, on screen: NSScreen) {
        generation += 1
        hideWork?.cancel()
        hideWork = nil

        let visible = screen.visibleFrame
        let backing = max(1, screen.backingScaleFactor)
        let maxWidth = visible.width * 0.5
        let maxHeight = visible.height * 0.48
        let pixelSource = image.size
        guard pixelSource.width > 0, pixelSource.height > 0 else { return }

        // Thumbnailer returns NSImage sized in pixels; convert to native screen
        // points so Retina screenshots preview crisp at 1:1 instead of 200%.
        let naturalPoints = NSSize(width: pixelSource.width / backing,
                                   height: pixelSource.height / backing)
        let factor = min(maxWidth / naturalPoints.width, maxHeight / naturalPoints.height, 1)
        let displayW = max(120, (naturalPoints.width * factor).rounded())
        let displayH = max(80, (naturalPoints.height * factor).rounded())
        let fitScale = min(maxWidth / displayW, maxHeight / displayH, 1)
        let size = NSSize(width: (displayW * fitScale).rounded() + Self.padding * 2,
                          height: (displayH * fitScale).rounded() + Self.padding * 2)

        // Below the card, or above it when there is no room.
        var origin = NSPoint(x: rect.midX - size.width / 2, y: rect.minY - size.height - 10)
        var enterFromAbove = false
        if origin.y < visible.minY + 12 {
            origin = NSPoint(x: rect.midX - size.width / 2, y: rect.maxY + 10)
            enterFromAbove = true
        }
        origin.x = min(max(visible.minX + 12, origin.x), visible.maxX - size.width - 12)
        // Use the same menu-bar bottom edge that Shelf uses (works with auto-hide menu bar).
        let lineBottom = Displays.menuBarBottom(of: screen) - ShelfContentView.height
        origin.y = min(max(visible.minY + 12, origin.y), lineBottom - size.height - 10)
        let target = CGRect(origin: origin, size: size)

        let panel = self.panel ?? makePanel()
        self.panel = panel
        content?.show(url: url, still: image)

        let slide: CGFloat = enterFromAbove ? 8 : -8
        panel.alphaValue = 0
        panel.setFrame(target.offsetBy(dx: 0, dy: slide), display: false)
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    func cancelHide() {
        hideWork?.cancel()
        hideWork = nil
    }

    func hide(after delay: TimeInterval = 0) {
        hideWork?.cancel()
        guard self.panel != nil else { return }
        generation += 1
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                guard token == self.generation else { return }
                // Always stop animated GIF playback when hiding so timers never
                // keep burning CPU in the background.
                self.content?.stopAnimation()
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.12
                    context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    panel.animator().alphaValue = 0
                }, completionHandler: {
                    MainActor.assumeIsolated {
                        guard token == self.generation else { return }
                        panel.orderOut(nil)
                    }
                })
            }
        }
        hideWork = work
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            work.perform()
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = PreviewContentView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        content = view
        panel.contentView = view
        return panel
    }
}

/// Draws the picture itself (or animated GIF frames decoded asynchronously off
/// the main thread).
final class PreviewContentView: NSView {
    private var image: NSImage?
    private var frames: [CGImage] = []
    private var frameDelays: [Double] = []
    private var frameIndex = 0
    private var frameTimer: Timer?
    private var loadGeneration = 0

    func show(url: URL, still: NSImage) {
        stopAnimation()
        image = still
        frameIndex = 0
        needsDisplay = true

        guard GIFFile.isAnimated(url) else { return }
        loadGeneration += 1
        let token = loadGeneration
        Task { @MainActor [weak self] in
            let (frames, delays) = await GIFFile.loadFrames(url)
            guard let self, self.loadGeneration == token, frames.count > 1,
                  self.window?.isVisible == true else { return }
            self.frames = frames
            self.frameDelays = delays
            self.frameIndex = 0
            self.needsDisplay = true
            self.scheduleNextFrame()
        }
    }

    private func scheduleNextFrame() {
        frameTimer?.invalidate()
        guard !frames.isEmpty else { return }
        let delay = frameIndex < frameDelays.count ? frameDelays[frameIndex] : 0.1
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.frames.isEmpty, self.window?.isVisible == true else {
                    self?.stopAnimation()
                    return
                }
                self.frameIndex = (self.frameIndex + 1) % self.frames.count
                self.needsDisplay = true
                self.scheduleNextFrame()
            }
        }
        timer.tolerance = min(0.02, delay * 0.2)
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    func stopAnimation() {
        loadGeneration += 1
        frameTimer?.invalidate()
        frameTimer = nil
        frames = []
        frameDelays = []
    }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let currentCG: CGImage?
        let currentSize: NSSize
        if !frames.isEmpty, frameIndex < frames.count {
            let frame = frames[frameIndex]
            currentCG = frame
            currentSize = NSSize(width: frame.width, height: frame.height)
        } else if let image, image.size.width > 0, image.size.height > 0 {
            currentCG = nil
            currentSize = image.size
        } else {
            return
        }

        let box = bounds.insetBy(dx: PreviewPanel.padding, dy: PreviewPanel.padding)
        let aspect = currentSize.width / max(1, currentSize.height)
        var rect = box
        if box.width / box.height > aspect {
            rect.size.width = box.height * aspect
            rect.origin.x = box.minX + (box.width - rect.width) / 2
        } else {
            rect.size.height = box.width / aspect
            rect.origin.y = box.minY + (box.height - rect.height) / 2
        }

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 12
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()

        if let cg = currentCG, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: rect)
        } else if let image {
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        }
        NSShadow().set()
    }
}
