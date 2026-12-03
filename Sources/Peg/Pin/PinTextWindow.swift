import AppKit

/// A pinned piece of text styled as a dark syntax-highlighted code card.
/// Drag to move, double-click or Esc to close, scroll to change type size,
/// ⌥+drag to select text, ⌥+scroll to scroll long pastes, ⌘+scroll for opacity.
final class PinTextWindow: NSPanel {
    static let padding: CGFloat = 14

    var onClose: (() -> Void)?
    private let text: String
    private let surface: PinTextSurface
    private var fontSize: CGFloat = 14
    private var currentOpacity: CGFloat = 1.0

    var isClickThrough: Bool {
        get { ignoresMouseEvents }
        set {
            ignoresMouseEvents = newValue
            if newValue, currentOpacity > 0.85 {
                setOpacity(0.75, showBadge: false)
            }
        }
    }

    var documentSize: NSSize {
        surface.documentSize(fontSize: fontSize)
    }

    init(text: String) {
        self.text = text
        surface = PinTextSurface(text: text, fontSize: 14)
        let size = NSSize(width: 480, height: 120)
        super.init(contentRect: NSRect(origin: .zero, size: size),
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

        surface.onZoom = { [weak self] delta in
            guard let self else { return }
            PinController.shared.noteZoom { [weak self] in self?.zoom(by: $0) }
            self.zoom(by: delta)
        }
        surface.onOpacityDelta = { [weak self] delta in
            self?.adjustOpacity(by: delta)
        }
        surface.onSetOpacity = { [weak self] value in
            self?.setOpacity(value, showBadge: true)
        }
        surface.onToggleClickThrough = { [weak self] in
            guard let self else { return }
            self.isClickThrough.toggle()
            if self.isClickThrough {
                HUDToast.shared.show("已开启鼠标穿透（可在菜单栏取消）", duration: 2.2)
            }
        }
        surface.onCloseWindow = { [weak self] in self?.close() }
        surface.onCopy = { [weak self] in
            guard let self else { return }
            Clip.copy(self.text)
            HUDToast.shared.show("已复制全部文字")
        }
        contentView = surface
        setContentSize(documentSize)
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
        if event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            surface.copySelectionOrAll()
            return
        }
        super.keyDown(with: event)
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
            surface.flashBadge("\(Int((currentOpacity * 100).rounded()))%")
        }
    }

    private func zoom(by delta: CGFloat) {
        guard delta != 0 else { return }
        let next = min(max(fontSize * (delta > 0 ? 1.08 : 0.92), 9), 40)
        guard next != fontSize else { return }
        let oldFrame = frame
        fontSize = next
        surface.fontSize = next
        let size = documentSize
        let origin = CGPoint(x: oldFrame.midX - size.width / 2,
                             y: oldFrame.midY - size.height / 2)
        setFrame(CGRect(origin: origin, size: size), display: true)
        surface.needsDisplay = true
    }
}

/// Draws the code card, visible-only clipped line numbers, and hosts selectable text.
final class PinTextSurface: NSView {
    var onZoom: ((CGFloat) -> Void)?
    var onOpacityDelta: ((CGFloat) -> Void)?
    var onSetOpacity: ((CGFloat) -> Void)?
    var onToggleClickThrough: (() -> Void)?
    var onCopy: (() -> Void)?
    var onCloseWindow: (() -> Void)?

    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private let text: String
    private let lines: [String]
    /// UTF-16 starting offsets of each line so visible-only gutter drawing is O(visible lines).
    private let lineOffsets: [Int]

    private var badgeText: String?
    private var badgeWork: DispatchWorkItem?

    private static let titleHeight: CGFloat = 30
    private static let padding: CGFloat = 18
    private static let maxWidth: CGFloat = 900

    var fontSize: CGFloat {
        didSet { applyText() }
    }

    init(text: String, fontSize: CGFloat) {
        self.text = text
        let splitLines = text.components(separatedBy: "\n")
        self.lines = splitLines
        var offsets: [Int] = []
        offsets.reserveCapacity(splitLines.count)
        var pos = 0
        for line in splitLines {
            offsets.append(pos)
            pos += (line as NSString).length + 1
        }
        self.lineOffsets = offsets
        self.fontSize = fontSize

        super.init(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(textDidScroll),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)
        addSubview(scrollView)

        applyText()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func copySelectionOrAll() {
        let range = textView.selectedRange()
        if range.length > 0, let ns = textView.string as NSString? {
            Clip.copy(ns.substring(with: range))
            HUDToast.shared.show("已复制选中文字")
        } else {
            onCopy?()
        }
    }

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

    // MARK: - Metrics

    private var lineHeight: CGFloat { CodeStyle.lineHeight(size: fontSize) }

    private var gutterWidth: CGFloat {
        let font = CodeStyle.font(size: fontSize)
        let digits = max(2, String(lines.count).count)
        return ceil(("8" as NSString).size(withAttributes: [.font: font]).width) * CGFloat(digits) + 12
    }

    private var maxTextHeight: CGFloat {
        let screen = Displays.underMouse() ?? NSScreen.main
        return ((screen?.visibleFrame.height ?? 900) * 0.72).rounded()
    }

    func documentSize(fontSize: CGFloat) -> NSSize {
        let font = CodeStyle.font(size: fontSize)
        let widest = lines.prefix(400).map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let content = min(Self.maxWidth, max(160, ceil(widest) + 16))
        let digits = max(2, String(lines.count).count)
        let gutter = ceil(("8" as NSString).size(withAttributes: [.font: font]).width) * CGFloat(digits) + 12
        let fullHeight = max(1, CGFloat(lines.count)) * CodeStyle.lineHeight(size: fontSize)
        let textHeight = min(fullHeight, maxTextHeight)
        let width = PinTextWindow.padding * 2 + Self.padding * 2 + gutter + content + 8
        let height = PinTextWindow.padding * 2 + Self.padding * 2 + Self.titleHeight + textHeight + 6
        return NSSize(width: min(width, Self.maxWidth + 110), height: height)
    }

    @objc private func textDidScroll() {
        needsDisplay = true
    }

    private func applyText() {
        // NOTE: Do NOT set `textView.textColor` afterwards — AppKit overwrites
        // `.foregroundColor` across the entire textStorage and wipes all syntax
        // highlighting!
        textView.textStorage?.setAttributedString(CodeStyle.highlight(text, size: fontSize))
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let card = bounds.insetBy(dx: PinTextWindow.padding, dy: PinTextWindow.padding)
        let top = card.minY + Self.padding + Self.titleHeight
        let frame = NSRect(x: card.minX + Self.padding + gutterWidth,
                           y: top,
                           width: max(40, card.width - Self.padding * 2 - gutterWidth),
                           height: max(10, card.maxY - top - Self.padding))
        scrollView.frame = frame

        let contentWidth = max(40, frame.width - 4)
        textView.textContainer?.containerSize = NSSize(width: contentWidth, height: .greatestFiniteMagnitude)
        if let layoutManager = textView.layoutManager, let container = textView.textContainer {
            layoutManager.ensureLayout(for: container)
            let used = ceil(layoutManager.usedRect(for: container).height) + 6
            textView.frame = NSRect(x: 0, y: 0, width: contentWidth, height: max(frame.height, used))
        } else {
            let needed = max(frame.height, CGFloat(lines.count) * lineHeight + 4)
            textView.frame = NSRect(x: 0, y: 0, width: contentWidth, height: needed)
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let card = bounds.insetBy(dx: PinTextWindow.padding, dy: PinTextWindow.padding)
        let radius = max(8, min(14, card.width * 0.02))

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 16
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.set()
        CodeStyle.background.setFill()
        NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius).fill()
        NSShadow().set()

        CodeStyle.border.setStroke()
        let edge = NSBezierPath(roundedRect: card.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: radius, yRadius: radius)
        edge.lineWidth = 1
        edge.stroke()

        drawTrafficLights(in: card)
        drawGutter(in: card)

        if let badgeText {
            drawBadge(badgeText, in: card)
        }
    }

    private func drawTrafficLights(in card: CGRect) {
        let diameter = max(7, min(12, fontSize * 0.65))
        let gap = diameter * 0.55
        var x = card.minX + Self.padding
        let y = card.minY + Self.padding * 0.65
        for colour in CodeStyle.trafficLights {
            colour.setFill()
            NSBezierPath(ovalIn: CGRect(x: x, y: y, width: diameter, height: diameter)).fill()
            x += diameter + gap
        }
    }

    /// Clipped, visible-only line number gutter so scrolling long code never
    /// bleeds over the traffic lights or out of the card.
    private func drawGutter(in card: CGRect) {
        guard let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return }
        let totalUTF16 = (textView.string as NSString).length
        guard totalUTF16 > 0 else { return }

        let clip = scrollView.contentView
        let visibleGlyphs = layoutManager.glyphRange(forBoundingRect: clip.bounds, in: container)
        let visibleChars = layoutManager.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)

        // Binary search for the first line overlapping `visibleChars.location`.
        let firstLine = lineIndex(forCharacter: visibleChars.location)
        let lastChar = NSMaxRange(visibleChars)

        let gutterClip = NSRect(x: card.minX,
                                y: scrollView.frame.minY,
                                width: Self.padding + gutterWidth,
                                height: scrollView.frame.height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: gutterClip).addClip()

        let font = CodeStyle.font(size: fontSize * 0.90)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: CodeStyle.gutter
        ]
        let originY = scrollView.frame.minY - clip.bounds.minY
        let columnRight = card.minX + Self.padding + gutterWidth - 12

        for index in firstLine..<lines.count {
            let charPos = lineOffsets[index]
            if charPos > lastChar { break }
            let clamped = min(charPos, max(0, totalUTF16 - 1))
            let glyph = layoutManager.glyphIndexForCharacter(at: clamped)
            guard glyph < layoutManager.numberOfGlyphs else { break }
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let label = "\(index + 1)" as NSString
            let size = label.size(withAttributes: attributes)
            let y = originY + fragment.minY + (fragment.height - size.height) / 2
            label.draw(at: NSPoint(x: columnRight - size.width, y: y), withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func lineIndex(forCharacter offset: Int) -> Int {
        var lo = 0
        var hi = lineOffsets.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineOffsets[mid] <= offset {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return lo
    }

    private func drawBadge(_ text: String, in card: CGRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let plate = CGRect(x: card.maxX - size.width - 24,
                           y: card.minY + 10,
                           width: size.width + 14,
                           height: size.height + 6)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: plate, xRadius: plate.height / 2, yRadius: plate.height / 2).fill()
        (text as NSString).draw(at: NSPoint(x: plate.minX + 7, y: plate.minY + 3), withAttributes: attrs)
    }

    // MARK: - Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let card = bounds.insetBy(dx: PinTextWindow.padding, dy: PinTextWindow.padding)
        guard card.contains(local) else { return nil }
        if NSEvent.modifierFlags.contains(.option) {
            return super.hitTest(point)
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        window?.orderFrontRegardless()
        window?.makeKey()
        if event.clickCount == 2 {
            onCloseWindow?()
            return
        }
        if event.modifierFlags.contains(.option) {
            super.mouseDown(with: event)
            return
        }
        window?.performDrag(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            onOpacityDelta?(event.scrollingDeltaY)
            return
        }
        if event.modifierFlags.contains(.option) {
            scrollView.scrollWheel(with: event)
            return
        }
        onZoom?(event.scrollingDeltaY)
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.orderFrontRegardless()
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "复制全部文字") { [weak self] in self?.onCopy?() })

        let opacityItem = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        for pct in [100, 80, 60, 40] {
            opacityMenu.addItem(ClosureMenuItem(title: "\(pct)%") { [weak self] in
                self?.onSetOpacity?(CGFloat(pct) / 100.0)
            })
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        menu.addItem(ClosureMenuItem(title: "开启鼠标穿透") { [weak self] in self?.onToggleClickThrough?() })

        let hint = NSMenuItem(title: "⌥ 拖动选字 / 滚轮滚动 · ⌘ 滚轮调透明度", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "关闭") { [weak self] in self?.onCloseWindow?() })
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
