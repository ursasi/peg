import AppKit
import CoreGraphics
import ImageIO

/// Screenshots that stay on screen. Drag to move, scroll to zoom, ⌘+scroll for
/// opacity, double-click or Esc to close, right-click for OCR/annotate/click-through.
@MainActor
final class PinController {
    static let shared = PinController()
    private var pins: [PinWindow] = []
    private var textPins: [PinTextWindow] = []
    private var cascade = 0
    private var scrollMonitor: Any?
    private var lastZoom: ((CGFloat) -> Void)?
    private var lastZoomTime = Date.distantPast

    var hasPins: Bool { !pins.isEmpty || !textPins.isEmpty }
    var hasClickThroughPins: Bool {
        pins.contains(where: \.isClickThrough) || textPins.contains(where: \.isClickThrough)
    }

    func disableAllClickThrough() {
        for pin in pins where pin.isClickThrough { pin.isClickThrough = false }
        for pin in textPins where pin.isClickThrough { pin.isClickThrough = false }
    }

    func pin(_ image: CGImage, at rect: CGRect) {
        let window = PinWindow(image: image, frame: rect)
        window.onClose = { [weak self, weak window] in
            guard let self, let window else { return }
            self.pins.removeAll { $0 === window }
        }
        pins.append(window)
        window.orderFrontRegardless()
    }

    @discardableResult
    func pinFromPasteboard() -> Bool {
        guard let item = PinWalk.shared.next() else { return false }
        let targetScreen = Displays.underMouse() ?? NSScreen.main
        switch item {
        case .image(let data):
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return false }
            pinCentered(cgImage, on: targetScreen)
        case .text(let text):
            pinText(text, on: targetScreen)
        case .file(let url):
            pinFile(at: url, on: targetScreen)
        }
        return true
    }

    func resetHistoryCursor() {
        PinWalk.shared.reset()
    }

    func pinText(_ text: String, on screen: NSScreen? = nil) {
        let target = screen ?? Displays.underMouse() ?? NSScreen.main
        let visible = target?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let window = PinTextWindow(text: text)
        let size = window.documentSize
        let step = CGFloat(cascade % 6) * 22
        cascade += 1
        let origin = CGPoint(x: visible.midX - size.width / 2 + step,
                             y: visible.midY - size.height / 2 - step)
        window.setFrameOrigin(origin)
        window.onClose = { [weak self, weak window] in
            guard let self, let window else { return }
            self.textPins.removeAll { $0 === window }
        }
        textPins.append(window)
        window.orderFrontRegardless()
    }

    static func textFromPasteboard() -> String? {
        let pasteboard = NSPasteboard.general
        guard let text = pasteboard.string(forType: .string) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : text
    }

    func pinFile(at url: URL, on screen: NSScreen? = nil) {
        guard let image = imageFromFile(url) else { return }
        pinCentered(image, on: screen ?? Displays.underMouse() ?? NSScreen.main)
    }

    func pinFile(at url: URL, centeredAt point: CGPoint) {
        guard let image = imageFromFile(url),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        else { return }
        let scale = screen.backingScaleFactor
        var size = NSSize(width: CGFloat(image.width) / scale,
                          height: CGFloat(image.height) / scale)
        let visible = screen.visibleFrame
        let limit = NSSize(width: visible.width * 0.85, height: visible.height * 0.85)
        let factor = min(1, min(limit.width / max(1, size.width), limit.height / max(1, size.height)))
        size.width *= factor
        size.height *= factor
        var origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        origin.x = min(max(visible.minX + 8, origin.x), visible.maxX - size.width - 8)
        origin.y = min(max(visible.minY + 8, origin.y), visible.maxY - size.height - 8)
        pin(image, at: CGRect(origin: origin, size: size))
    }

    private func imageFromFile(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    func pinCentered(_ image: CGImage, on screen: NSScreen?) {
        let target = screen ?? Displays.underMouse() ?? NSScreen.main
        guard let visible = target?.visibleFrame else { return }
        let scale = target?.backingScaleFactor ?? 2
        var size = NSSize(width: CGFloat(image.width) / scale,
                          height: CGFloat(image.height) / scale)
        let limit = NSSize(width: visible.width * 0.85, height: visible.height * 0.85)
        let factor = min(1, min(limit.width / max(1, size.width), limit.height / max(1, size.height)))
        size.width *= factor
        size.height *= factor
        let step = CGFloat(cascade % 6) * 22
        cascade += 1
        let rect = CGRect(x: visible.midX - size.width / 2 + step,
                          y: visible.midY - size.height / 2 - step,
                          width: size.width,
                          height: size.height)
        pin(image, at: rect)
    }

    static func imageFromPasteboard() -> CGImage? {
        let pasteboard = NSPasteboard.general
        if let data = pasteboard.data(forType: .png),
           let source = CGImageSourceCreateWithData(data as CFData, nil),
           let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return cg
        }
        if let image = NSImage(pasteboard: pasteboard) {
            var rect = CGRect(origin: .zero, size: image.size)
            if let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                return cgImage
            }
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first,
           let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        return nil
    }

    func closeAll() {
        pins.forEach { $0.close() }
        textPins.forEach { $0.close() }
        pins.removeAll()
        textPins.removeAll()
        cascade = 0
    }

    func scrollMonitorInstalled() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            // Never hijack scrolls aimed at Settings, History, Shelf, or Editor.
            if let win = event.window, !(win is PinWindow), !(win is PinTextWindow) {
                return event
            }
            let point = NSEvent.mouseLocation
            guard !self.pointerInsidePin(point) else { return event }
            guard Date().timeIntervalSince(self.lastZoomTime) < 0.7 else { return event }
            self.lastZoomTime = Date()
            self.lastZoom?(event.scrollingDeltaY)
            return nil
        }
    }

    private func pointerInsidePin(_ point: CGPoint) -> Bool {
        if pins.contains(where: { !$0.ignoresMouseEvents && $0.frame.contains(point) }) { return true }
        return textPins.contains(where: { !$0.ignoresMouseEvents && $0.frame.contains(point) })
    }

    func noteZoom(_ target: @escaping (CGFloat) -> Void) {
        lastZoom = target
        lastZoomTime = Date()
    }
}

final class PinWindow: NSPanel {
    static let padding: CGFloat = 24
    static let mat: CGFloat = 4

    var onClose: (() -> Void)?
    private let image: CGImage
    private let baseContentSize: NSSize
    private var scale: CGFloat = 1
    private var currentOpacity: CGFloat = 1.0
    private let pinView: PinImageView

    var isClickThrough: Bool {
        get { ignoresMouseEvents }
        set {
            ignoresMouseEvents = newValue
            if newValue, currentOpacity > 0.85 {
                setOpacity(0.75, showBadge: false)
            }
        }
    }

    init(image: CGImage, frame: CGRect) {
        self.image = image
        self.baseContentSize = frame.size
        let view = PinImageView(image: image)
        self.pinView = view
        super.init(contentRect: frame.insetBy(dx: -Self.padding, dy: -Self.padding),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false

        view.wantsLayer = true
        view.onZoom = { [weak self] delta in
            guard let self else { return }
            PinController.shared.noteZoom { [weak self] in self?.zoom(by: $0) }
            self.zoom(by: delta)
        }
        view.onOpacityDelta = { [weak self] delta in self?.adjustOpacity(by: delta) }
        view.onSetOpacity = { [weak self] value in self?.setOpacity(value, showBadge: true) }
        view.onToggleClickThrough = { [weak self] in
            guard let self else { return }
            self.isClickThrough.toggle()
            if self.isClickThrough {
                HUDToast.shared.show("已开启鼠标穿透（可在菜单栏取消）", duration: 2.2)
            }
        }
        view.onCopy = { [weak self] in self?.copyImage() }
        view.onOCR = { [weak self] in self?.runOCR() }
        view.onAnnotate = { [weak self] in self?.annotate() }
        view.onSave = { [weak self] in self?.saveImage() }
        view.onCloseWindow = { [weak self] in self?.close() }
        view.onDoubleClick = { [weak self] in self?.close() }
        contentView = view
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        super.close()
        onClose?()
        onClose = nil
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            close()
            return
        }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": copyImage(); return
            case "s": saveImage(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    private func copyImage() {
        let img = image
        DispatchQueue.global(qos: .userInitiated).async {
            guard let data = Clip.pngData(from: img) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Clip.copy(pngData: data)
                    HUDToast.shared.show("已复制贴图")
                }
            }
        }
    }

    private func saveImage() {
        let img = image
        DispatchQueue.global(qos: .userInitiated).async {
            guard let url = Storage.save(img) else { return }
            let thumb = Thumbnailer.make(from: img, maxPixel: 560, cacheFor: url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Shelf.shared.insert(url, thumb: thumb)
                    HUDToast.shared.show("已保存到 Peg 文件夹")
                }
            }
        }
    }

    private func runOCR() {
        let img = image
        let scr = screen ?? Displays.underMouse()
        Task { @MainActor in
            do {
                let text = try await TextOCR.recognize(img)
                Clip.copy(text)
                HUDToast.shared.show("已识别并复制 \(text.count) 字", on: scr)
            } catch {
                HUDToast.shared.show("未识别到文字", on: scr)
            }
        }
    }

    private func annotate() {
        let img = image
        let scr = screen ?? Displays.underMouse()
        close()
        AnnotationEditor.shared.present(image: img, on: scr)
    }

    private func adjustOpacity(by delta: CGFloat) {
        guard delta != 0 else { return }
        let step: CGFloat = delta > 0 ? 0.06 : -0.06
        setOpacity(min(1.0, max(0.20, currentOpacity + step)), showBadge: true)
    }

    func setOpacity(_ value: CGFloat, showBadge: Bool) {
        currentOpacity = min(1.0, max(0.20, value))
        alphaValue = currentOpacity
        if showBadge {
            pinView.flashBadge("\(Int((currentOpacity * 100).rounded()))%")
        }
    }

    /// Scales ONLY the content image dimensions (not the 24pt shadow padding),
    /// so small pins never collapse to zero when zoomed down.
    private func zoom(by delta: CGFloat) {
        guard delta != 0 else { return }
        let step: CGFloat = delta > 0 ? 1.08 : 0.92
        let next = min(max(scale * step, 0.2), 6)
        guard next != scale else { return }
        scale = next

        let newContentW = max(32, (baseContentSize.width * scale).rounded())
        let newContentH = max(32, (baseContentSize.height * scale).rounded())
        let newW = newContentW + Self.padding * 2
        let newH = newContentH + Self.padding * 2

        let centre = CGPoint(x: frame.midX, y: frame.midY)
        let nextFrame = NSRect(x: centre.x - newW / 2, y: centre.y - newH / 2, width: newW, height: newH)
        setFrame(nextFrame, display: true)
    }
}

final class PinImageView: NSView {
    private let image: CGImage
    var onZoom: ((CGFloat) -> Void)?
    var onOpacityDelta: ((CGFloat) -> Void)?
    var onSetOpacity: ((CGFloat) -> Void)?
    var onToggleClickThrough: (() -> Void)?
    var onCopy: (() -> Void)?
    var onOCR: (() -> Void)?
    var onAnnotate: (() -> Void)?
    var onSave: (() -> Void)?
    var onCloseWindow: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private var badgeText: String?
    private var badgeWork: DispatchWorkItem?

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func flashBadge(_ text: String) {
        badgeText = text
        badgeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.badgeText = nil
                self?.needsDisplay = true
            }
        }
        badgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: work)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let content = bounds.insetBy(dx: PinWindow.padding, dy: PinWindow.padding)
        guard content.width > 0, content.height > 0 else { return }
        let radius = max(4, min(12, content.width * 0.02))
        let mat = content.insetBy(dx: -PinWindow.mat, dy: -PinWindow.mat)
        let matRadius = radius + PinWindow.mat

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.set()
        NSColor(calibratedWhite: 0.97, alpha: 1).setFill()
        NSBezierPath(roundedRect: mat, xRadius: matRadius, yRadius: matRadius).fill()
        NSShadow().set()

        if let cg = NSGraphicsContext.current?.cgContext {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: content, xRadius: radius, yRadius: radius).addClip()
            cg.interpolationQuality = .high
            cg.translateBy(x: 0, y: content.minY + content.maxY)
            cg.scaleBy(x: 1, y: -1)
            cg.draw(image, in: content)
            NSGraphicsContext.restoreGraphicsState()
        }

        let pictureEdge = NSBezierPath(roundedRect: content.insetBy(dx: 0.5, dy: 0.5),
                                       xRadius: radius, yRadius: radius)
        pictureEdge.lineWidth = 1
        NSColor.black.withAlphaComponent(0.18).setStroke()
        pictureEdge.stroke()

        let outer = NSBezierPath(roundedRect: mat.insetBy(dx: 0.6, dy: 0.6),
                                 xRadius: matRadius, yRadius: matRadius)
        outer.lineWidth = 1.2
        NSColor.black.withAlphaComponent(0.38).setStroke()
        outer.stroke()

        if let badgeText {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let size = (badgeText as NSString).size(withAttributes: attrs)
            let plate = CGRect(x: content.maxX - size.width - 20,
                               y: content.minY + 8,
                               width: size.width + 14,
                               height: size.height + 6)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: plate, xRadius: plate.height / 2, yRadius: plate.height / 2).fill()
            (badgeText as NSString).draw(at: NSPoint(x: plate.minX + 7, y: plate.minY + 3), withAttributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.orderFrontRegardless()
        window?.makeKey()
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        window?.performDrag(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let inset = PinWindow.padding - PinWindow.mat
        guard bounds.insetBy(dx: inset, dy: inset).contains(local) else {
            return nil
        }
        return self
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            onOpacityDelta?(event.scrollingDeltaY)
            return
        }
        onZoom?(event.scrollingDeltaY)
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.orderFrontRegardless()
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "复制 (⌘C)") { [weak self] in self?.onCopy?() })
        menu.addItem(ClosureMenuItem(title: "识别文字 (OCR)") { [weak self] in self?.onOCR?() })
        menu.addItem(ClosureMenuItem(title: "标注…") { [weak self] in self?.onAnnotate?() })
        menu.addItem(ClosureMenuItem(title: "保存到 Peg 文件夹 (⌘S)") { [weak self] in self?.onSave?() })

        let opacityItem = NSMenuItem(title: "透明度 (⌘+滚轮)", action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for pct in [100, 80, 60, 40] {
            opacityMenu.addItem(ClosureMenuItem(title: "\(pct)%") { [weak self] in
                self?.onSetOpacity?(CGFloat(pct) / 100.0)
            })
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        menu.addItem(ClosureMenuItem(title: "开启鼠标穿透") { [weak self] in self?.onToggleClickThrough?() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "关闭") { [weak self] in self?.onCloseWindow?() })
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action: @escaping () -> Void) {
        self.handler = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

final class PinDragItem: NSObject, NSPasteboardWriting {
    static let type = NSPasteboard.PasteboardType("com.zhangshuohua.peg.pin")
    let url: URL

    init(url: URL) {
        self.url = url
        super.init()
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [Self.type]
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        url.absoluteString
    }
}
