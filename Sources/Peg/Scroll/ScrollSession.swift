import AppKit
import CoreGraphics
import CoreMedia
import ImageIO
import UniformTypeIdentifiers
import ScreenCaptureKit
import VideoToolbox

/// Background worker owning the stitcher so frame conversion, matching, and
/// preview downscaling never block the main thread.
private final class ScrollWorker: @unchecked Sendable {
    let queue = DispatchQueue(label: "com.zhangshuohua.peg.scroll-worker", qos: .userInitiated)
    private let stateLock = NSLock()
    private var busy = false
    private var active = true

    private var stitcher = ScrollStitcher()
    private var lastTimestamp: Double = -1
    private var expectedSize: CGSize = .zero
    private var screenWidth: CGFloat = 1
    private var region: CGRect = .zero
    private var dumpedFrames = 0
    private var debugPrevious: ScrollFrame?

    var onPreview: ((CGImage?, Int, Int) -> Void)?
    var onWarnFast: (() -> Void)?

    func configure(region: CGRect, expectedSize: CGSize, screenWidth: CGFloat) {
        queue.sync {
            self.region = region
            self.expectedSize = expectedSize
            self.screenWidth = max(1, screenWidth)
            self.stitcher = ScrollStitcher()
            self.lastTimestamp = -1
            self.dumpedFrames = 0
            self.debugPrevious = nil
        }
    }

    func enqueue(_ image: CGImage, timestamp: Double) {
        stateLock.lock()
        guard active, !busy else {
            stateLock.unlock()
            return
        }
        busy = true
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                self.busy = false
                self.stateLock.unlock()
            }
            self.process(image, timestamp: timestamp)
        }
    }

    func finishImage() -> CGImage? {
        stateLock.lock()
        active = false
        stateLock.unlock()
        return queue.sync {
            let result = stitcher.image()
            stitcher = ScrollStitcher()
            lastTimestamp = -1
            return result
        }
    }

    func cancel() {
        stateLock.lock()
        active = false
        stateLock.unlock()
        queue.async { [weak self] in
            self?.stitcher = ScrollStitcher()
            self?.lastTimestamp = -1
        }
    }

    private func process(_ image: CGImage, timestamp: Double) {
        if timestamp > 0, timestamp <= lastTimestamp { return }
        lastTimestamp = timestamp

        let frame: ScrollFrame?
        if abs(CGFloat(image.width) - expectedSize.width) < 2,
           abs(CGFloat(image.height) - expectedSize.height) < 2 {
            frame = ScrollFrame(image: image)
        } else {
            let scale = CGFloat(image.width) / screenWidth
            let rect = CGRect(x: region.minX * scale,
                              y: region.minY * scale,
                              width: region.width * scale,
                              height: region.height * scale).integral
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard rect.width >= 8, rect.height >= 8, let cropped = image.cropping(to: rect) else { return }
            frame = ScrollFrame(image: cropped)
        }
        guard let frame else { return }

        if ProcessInfo.processInfo.environment["PEG_DUMP"] == "1", dumpedFrames < 40 {
            dumpFrame(frame)
        }

        let update = stitcher.ingest(frame)
        if ProcessInfo.processInfo.environment["PEG_DEBUG"] == "1" {
            NSLog("Peg scroll %dx%d -> %@", frame.width, frame.height, String(describing: update))
        }
        switch update {
        case .seeded, .appended:
            let preview = stitcher.previewImage()
            let w = stitcher.width
            let h = stitcher.totalHeight
            let cb = onPreview
            DispatchQueue.main.async { cb?(preview, w, h) }
        case .failed:
            if ProcessInfo.processInfo.environment["PEG_DEBUG"] == "1", let before = debugPrevious {
                NSLog("Peg scroll fail: %@", ScrollMatcher.diagnose(before, frame))
            }
            let warn = onWarnFast
            DispatchQueue.main.async { warn?() }
        case .unchanged, .ignored:
            break
        }
        if ProcessInfo.processInfo.environment["PEG_DEBUG"] == "1" { debugPrevious = frame }
    }

    private func dumpFrame(_ frame: ScrollFrame) {
        dumpedFrames += 1
        guard let provider = CGDataProvider(data: Data(frame.bytes) as CFData),
              let image = CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: frame.width * 4,
                                  space: frame.colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent)
        else { return }
        let url = URL(fileURLWithPath: String(format: "/tmp/pegdump-%03d.png", dumpedFrames))
        if let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
    }
}

/// Scrolling capture: the user scrolls a window by hand while we capture,
/// match and stitch frames on a background queue, updating a live preview HUD.
@MainActor
final class ScrollSession {
    static let shared = ScrollSession()

    private(set) var isActive = false

    private var screen: NSScreen?
    private var region: CGRect = .zero
    private var border: NSWindow?
    private var hud: ScrollHUD?
    private var filter: SCContentFilter?
    private var display: SCDisplay?
    private var stream: SCStream?
    private var receiver: ScrollFrameReceiver?
    private var worker: ScrollWorker?
    private var task: Task<Void, Never>?

    func start(region: CGRect, screen: NSScreen) {
        guard !isActive else { return }
        isActive = true
        self.screen = screen
        self.region = region

        showBorder(on: screen)
        let hud = ScrollHUD()
        hud.onFinish = { [weak self] in self?.finish() }
        hud.onCancel = { [weak self] in self?.cancel() }
        hud.show(region: region, on: screen)
        self.hud = hud

        let worker = ScrollWorker()
        worker.onPreview = { [weak self] image, width, height in
            MainActor.assumeIsolated {
                self?.hud?.setPreview(image, sizeText: "\(width) × \(height) px")
            }
        }
        worker.onWarnFast = { [weak self] in
            MainActor.assumeIsolated {
                self?.hud?.flashWarning("滚太快了，慢一点")
            }
        }
        self.worker = worker

        startStream()

        if let raw = ProcessInfo.processInfo.environment["PEG_SCROLL_AUTOFINISH"],
           let seconds = Double(raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                MainActor.assumeIsolated { self?.finish() }
            }
        }
    }

    func cancel() {
        guard isActive else { return }
        worker?.cancel()
        stop()
    }

    func finish() {
        guard isActive else { return }
        let currentWorker = worker
        stop()
        guard let currentWorker else { return }

        let autoCopy = Prefs.autoCopy
        let needsPNG = autoCopy || Prefs.format == .png
        DispatchQueue.global(qos: .userInitiated).async {
            guard let raw = currentWorker.finishImage() else { return }
            let finished = Rounded.apply(raw)
            let pngData = needsPNG ? Clip.pngData(from: finished) : nil
            if autoCopy, let pngData {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { Clip.copy(pngData: pngData) }
                }
            }
            let url = Storage.save(finished, preEncodedPNG: pngData)
            let thumb = url.flatMap { Thumbnailer.make(from: finished, maxPixel: 560, cacheFor: $0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let url { Shelf.shared.insert(url, thumb: thumb) }
                    Shelf.shared.flash()
                }
            }
        }
    }

    private func stop() {
        isActive = false
        task?.cancel()
        task = nil
        border?.orderOut(nil)
        border = nil
        hud?.close()
        hud = nil
        stream?.stopCapture { _ in }
        stream = nil
        receiver = nil
        filter = nil
        display = nil
        worker = nil
    }

    private func startStream() {
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.openStream()
            } catch {
                self.hud?.setStatus("无法采集：\(error.localizedDescription)")
            }
        }
    }

    private func openStream() async throws {
        guard let screen, let displayID = Displays.id(of: screen), let worker else { return }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let match = content.displays.first(where: { $0.displayID == displayID }) else {
            hud?.setStatus("找不到显示器")
            return
        }
        let me = content.applications.first { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = me.map {
            SCContentFilter(display: match, excludingApplications: [$0], exceptingWindows: [])
        } ?? SCContentFilter(display: match, excludingWindows: [])
        let mode = CGDisplayCopyDisplayMode(match.displayID)
        let screenScale = CGFloat(mode?.pixelWidth ?? match.width) / max(1, screen.frame.width)
        let expectedSize = CGSize(width: (region.width * screenScale).rounded(),
                                  height: (region.height * screenScale).rounded())

        worker.configure(region: region, expectedSize: expectedSize, screenWidth: screen.frame.width)

        let config = SCStreamConfiguration()
        config.sourceRect = region
        config.width = max(2, Int(expectedSize.width))
        config.height = max(2, Int(expectedSize.height))
        config.showsCursor = false
        config.scalesToFit = false
        config.captureResolution = .best
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 12)
        config.queueDepth = 4

        let receiver = ScrollFrameReceiver { [weak worker] image, timestamp in
            worker?.enqueue(image, timestamp: timestamp)
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: receiver.queue)
        try await stream.startCapture()

        guard isActive else {
            try? await stream.stopCapture()
            return
        }
        self.filter = filter
        self.display = match
        self.receiver = receiver
        self.stream = stream
    }

    private func showBorder(on screen: NSScreen) {
        let window = NSWindow(contentRect: screen.frame,
                              styleMask: [.borderless],
                              backing: .buffered,
                              defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .screenSaver
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false
        window.contentView = ScrollBorderView(region: region)
        window.setFrame(screen.frame, display: false)
        window.orderFrontRegardless()
        border = window
    }
}

final class ScrollBorderView: NSView {
    private let region: CGRect

    init(region: CGRect) {
        self.region = region
        super.init(frame: NSRect(origin: .zero, size: region.size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let outside = NSBezierPath(rect: bounds)
        outside.append(NSBezierPath(rect: region))
        outside.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.30).setFill()
        outside.fill()

        FrameStyle.draw(in: region)
    }
}

/// Non-activating live preview HUD beside the scrolling region so keyboard
/// scrolling (Space / PageDown / arrows) stays focused on the target app.
@MainActor
final class ScrollHUD {
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?

    private var panel: NSPanel?
    private var content: ScrollHUDView?

    func show(region: CGRect, on screen: NSScreen) {
        let size = NSSize(width: 256, height: 364)
        let gap: CGFloat = 14
        let margin: CGFloat = 8

        var origin = CGPoint(x: region.maxX + gap, y: region.midY - size.height / 2)
        if origin.x + size.width > screen.frame.width - margin {
            let left = region.minX - size.width - gap
            if left >= margin {
                origin.x = left
            } else if region.maxY + gap + size.height <= screen.frame.height - margin {
                origin = CGPoint(x: region.minX, y: region.maxY + gap)
            } else if region.minY - gap - size.height >= margin {
                origin = CGPoint(x: region.minX, y: region.minY - size.height - gap)
            }
        }
        origin.x = min(max(margin, origin.x), screen.frame.width - size.width - margin)
        origin.y = min(max(margin, origin.y), screen.frame.height - size.height - margin)
        let rect = CGRect(origin: origin, size: size)

        let view = ScrollHUDView(frame: rect)
        view.onFinish = { [weak self] in self?.onFinish?() }
        view.onCancel = { [weak self] in self?.onCancel?() }
        content = view

        let panel = NSPanel(contentRect: Displays.appKitRect(fromLocalTopLeft: rect, on: screen),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .screenSaver + 1
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.contentView = view
        // Non-activating orderFront so the user's browser/editor keeps keyboard focus.
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func setStatus(_ text: String) { content?.setStatus(text) }

    func setPreview(_ image: CGImage?, sizeText: String) {
        content?.setPreview(image, sizeText: sizeText)
    }

    func flashWarning(_ text: String) {
        content?.flashWarning(text)
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
        content = nil
    }
}

final class ScrollHUDView: NSView {
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?

    private let title = NSTextField(labelWithString: "滚动截图")
    private let sizeBadge = NSTextField(labelWithString: "")
    private let preview = ScrollPreviewView(frame: .zero)
    private let hint = NSTextField(labelWithString: "")
    private let doneButton = NSButton(title: "完成", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)
    private var warningWork: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        layer?.cornerRadius = 14
        layer?.masksToBounds = true

        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .white
        addSubview(title)

        sizeBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        sizeBadge.textColor = NSColor.white.withAlphaComponent(0.65)
        sizeBadge.alignment = .right
        addSubview(sizeBadge)

        preview.message = "在框内缓慢滚动"
        addSubview(preview)

        let finishKey = ShortcutStore.shortcut(for: .scroll).display
        hint.stringValue = "按 \(finishKey) 或点击「完成」结束"
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = NSColor.white.withAlphaComponent(0.50)
        addSubview(hint)

        doneButton.bezelStyle = .rounded
        doneButton.target = self
        doneButton.action = #selector(finish)
        doneButton.keyEquivalent = "\r"
        addSubview(doneButton)

        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        addSubview(cancelButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func setPreview(_ image: CGImage?, sizeText: String) {
        preview.image = image
        sizeBadge.stringValue = sizeText
        needsLayout = true
    }

    func setStatus(_ text: String) {
        preview.message = text
    }

    func flashWarning(_ text: String) {
        preview.warning = text
        warningWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.preview.warning = nil }
        }
        warningWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 14
        title.sizeToFit()
        title.frame.origin = NSPoint(x: pad, y: 14)

        sizeBadge.sizeToFit()
        sizeBadge.frame.origin = NSPoint(x: bounds.width - pad - sizeBadge.frame.width, y: 15)

        let buttonSize = NSSize(width: 68, height: 26)
        let buttonY = bounds.height - pad - buttonSize.height
        hint.sizeToFit()
        let hintY = buttonY - 8 - hint.frame.height
        hint.frame.origin = NSPoint(x: pad, y: hintY)

        preview.frame = NSRect(x: pad,
                               y: title.frame.maxY + 10,
                               width: bounds.width - pad * 2,
                               height: max(60, hintY - 10 - (title.frame.maxY + 10)))

        doneButton.frame = NSRect(x: bounds.width - pad - buttonSize.width,
                                  y: buttonY, width: buttonSize.width, height: buttonSize.height)
        cancelButton.frame = NSRect(x: doneButton.frame.minX - buttonSize.width - 8,
                                    y: buttonY, width: buttonSize.width, height: buttonSize.height)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCancel?()
        case 36, 76: onFinish?()
        default: super.keyDown(with: event)
        }
    }

    @objc private func finish() { onFinish?() }
    @objc private func cancel() { onCancel?() }
}

final class ScrollPreviewView: NSView {
    var image: CGImage? {
        didSet {
            if image != nil { message = nil }
            needsDisplay = true
        }
    }

    var message: String? { didSet { needsDisplay = true } }
    var warning: String? { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.055).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()

        if let image, image.width > 0, image.height > 0 {
            let available = bounds.insetBy(dx: 5, dy: 5)
            let scale = min(available.width / CGFloat(image.width),
                            available.height / CGFloat(image.height))
            let size = CGSize(width: max(1, CGFloat(image.width) * scale),
                              height: max(1, CGFloat(image.height) * scale))
            let frame = CGRect(x: available.midX - size.width / 2,
                               y: available.midY - size.height / 2,
                               width: size.width, height: size.height)

            if let cg = NSGraphicsContext.current?.cgContext {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3).addClip()
                cg.interpolationQuality = .high
                cg.translateBy(x: 0, y: frame.minY + frame.maxY)
                cg.scaleBy(x: 1, y: -1)
                cg.draw(image, in: frame)
                NSGraphicsContext.restoreGraphicsState()
            }

            NSColor.white.withAlphaComponent(0.16).setStroke()
            let border = NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3)
            border.lineWidth = 1
            border.stroke()
        }

        if let message, !message.isEmpty {
            drawPill(message, color: NSColor.black.withAlphaComponent(0.62), atBottom: false)
        }
        if let warning, !warning.isEmpty {
            drawPill(warning, color: NSColor.systemOrange.withAlphaComponent(0.90), atBottom: true)
        }
    }

    private func drawPill(_ text: String, color: NSColor, atBottom: Bool) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.96),
            .paragraphStyle: paragraph
        ]
        let maxWidth = max(40, bounds.width - 24)
        let measured = (text as NSString).boundingRect(
            with: NSSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes)
        let size = CGSize(width: min(maxWidth, ceil(measured.width) + 18),
                          height: ceil(measured.height) + 10)
        let y = atBottom ? bounds.maxY - size.height - 10 : bounds.midY - size.height / 2
        let plate = CGRect(x: bounds.midX - size.width / 2, y: y, width: size.width, height: size.height)
        color.setFill()
        NSBezierPath(roundedRect: plate, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(with: plate.insetBy(dx: 9, dy: 5),
                                options: [.usesLineFragmentOrigin, .usesFontLeading],
                                attributes: attributes)
    }
}
