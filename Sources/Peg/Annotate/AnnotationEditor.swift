import AppKit

/// Borderless key window that hosts a scrollable AnnotationCanvas and toolbar,
/// used when opening a shot from History, Shelf, or Pin for markup.
@MainActor
final class AnnotationEditor {
    static let shared = AnnotationEditor()

    private var panel: NSPanel?
    private var canvas: AnnotationCanvas?
    private var toolbar: AnnotationToolbar?
    private var monitor: Any?

    var isOpen: Bool { panel != nil }

    func present(image: CGImage, on screen: NSScreen?, tool: AnnotationTool? = nil) {
        close()

        let target = screen ?? Displays.underMouse() ?? NSScreen.main
        let backing = target?.backingScaleFactor ?? 2
        let visible = target?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)

        let maxCanvasW = visible.width * 0.86
        let maxCanvasH = visible.height * 0.72
        let naturalW = CGFloat(image.width) / backing
        let naturalH = CGFloat(image.height) / backing
        let isTall = naturalH > naturalW * 2.2 && naturalH > maxCanvasH

        // Tall scroll captures keep legible width inside a scroll view instead
        // of shrinking to an unreadable vertical sliver.
        let scale: CGFloat
        if isTall {
            let fitW = min(1.0 / backing, maxCanvasW / CGFloat(image.width))
            scale = max(fitW, min(1.0 / backing, 620 / CGFloat(image.width)))
        } else {
            var s = max(1 / backing, min(1.0, 560 / CGFloat(max(image.width, image.height))))
            s = min(s, maxCanvasW / CGFloat(image.width))
            s = min(s, maxCanvasH / CGFloat(image.height))
            scale = max(0.05, s)
        }

        let canvas = AnnotationCanvas(image: image, scale: scale)
        canvas.tool = tool ?? .rect
        canvas.lineWidth = max(2, (4 / scale).rounded())
        canvas.textSize = max(16, (24 / scale).rounded())
        let toolbar = AnnotationToolbar()
        toolbar.select(canvas.tool)
        self.canvas = canvas
        self.toolbar = toolbar

        let padding: CGFloat = 14
        let toolbarHeight: CGFloat = 52
        let minToolbarWidth: CGFloat = 760
        let viewportW = min(maxCanvasW, max(canvas.intrinsicContentSize.width, minToolbarWidth))
        let viewportH = min(maxCanvasH, max(200, canvas.intrinsicContentSize.height))
        let size = NSSize(width: viewportW + padding * 2,
                          height: viewportH + toolbarHeight + padding * 2)

        let root = NSView(frame: NSRect(origin: .zero, size: size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1).cgColor
        root.layer?.cornerRadius = 14
        root.layer?.masksToBounds = true

        let scroller = NSScrollView(frame: NSRect(x: padding, y: toolbarHeight + padding,
                                                  width: viewportW, height: viewportH))
        scroller.drawsBackground = true
        scroller.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1)
        scroller.hasVerticalScroller = canvas.intrinsicContentSize.height > viewportH + 1
        scroller.hasHorizontalScroller = canvas.intrinsicContentSize.width > viewportW + 1
        scroller.autohidesScrollers = true
        scroller.borderType = .noBorder
        scroller.wantsLayer = true
        scroller.layer?.cornerRadius = 6
        scroller.layer?.masksToBounds = true

        // Center canvas inside scroll view when smaller than toolbar width.
        let docW = max(viewportW, canvas.intrinsicContentSize.width)
        let docH = max(viewportH, canvas.intrinsicContentSize.height)
        let docContainer = FlippedContainerView(frame: NSRect(x: 0, y: 0, width: docW, height: docH))
        canvas.frame = NSRect(x: ((docW - canvas.intrinsicContentSize.width) / 2).rounded(),
                              y: ((docH - canvas.intrinsicContentSize.height) / 2).rounded(),
                              width: canvas.intrinsicContentSize.width,
                              height: canvas.intrinsicContentSize.height)
        docContainer.addSubview(canvas)
        scroller.documentView = docContainer
        root.addSubview(scroller)

        toolbar.frame = NSRect(x: padding, y: padding,
                               width: size.width - padding * 2, height: toolbarHeight - 8)
        toolbar.autoresizingMask = [.width]
        root.addSubview(toolbar)

        toolbar.onTool = { [weak self] selected in self?.canvas?.setTool(selected) }
        toolbar.onColor = { [weak self] colour in self?.canvas?.color = colour }
        toolbar.onWidth = { [weak self] width in
            guard let self, let canvas = self.canvas else { return }
            canvas.lineWidth = max(1, (width / canvas.scale).rounded())
        }
        toolbar.onUndo = { [weak self] in self?.canvas?.undo() }
        toolbar.onRedo = { [weak self] in self?.canvas?.redo() }
        toolbar.onOCR = { [weak self] in self?.runOCR() }
        toolbar.onPin = { [weak self] in self?.pin() }
        toolbar.onCopy = { [weak self] in self?.copy() }
        toolbar.onSave = { [weak self] in self?.save() }
        toolbar.onDone = { [weak self] in self?.done() }
        canvas.onToolChange = { [weak toolbar] t in toolbar?.select(t) }
        canvas.onChange = { [weak self] in
            guard let self, let canvas = self.canvas else { return }
            self.toolbar?.updateHistoryState(canUndo: canvas.canUndo, canRedo: canvas.canRedo)
        }
        toolbar.updateHistoryState(canUndo: false, canRedo: false)

        let panel = EditorPanel(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.borderless],
                                backing: .buffered,
                                defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = root
        panel.center()
        if let visible = target?.visibleFrame {
            var frame = panel.frame
            frame.origin.x = min(max(frame.origin.x, visible.minX + 20), visible.maxX - frame.width - 20)
            frame.origin.y = min(max(frame.origin.y, visible.minY + 20), visible.maxY - frame.height - 20)
            panel.setFrame(frame, display: false)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(canvas)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = panel

        if ProcessInfo.processInfo.environment["PEG_DEMO_SHAPES"] == "1" {
            canvas.addShapes(AnnotationSample.shapes(for: image))
        }

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isOpen, event.window === self.panel else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        if let responder = panel?.firstResponder, responder is NSTextView || responder is NSTextField {
            return false
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": copy(); return true
            case "s": save(); return true
            case "z":
                if mods.contains(.shift) { canvas?.redo() } else { canvas?.undo() }
                return true
            case "w": close(); return true
            default: return false
            }
        }
        if mods.subtracting(.shift).isEmpty {
            switch event.keyCode {
            case 53: // Esc: exit tool first, then close
                if canvas?.tool != nil {
                    canvas?.setTool(nil)
                } else {
                    close()
                }
                return true
            case 36, 76: done(); return true
            case 35: pin(); return true  // P
            case 14: runOCR(); return true // E
            default: break
            }
        }
        return false
    }

    // MARK: - Output

    private func rendered() -> CGImage? {
        guard let canvas else { return nil }
        canvas.endTextEditing(commit: true)
        return AnnotationRenderer.flatten(canvas.image, shapes: canvas.shapes)
    }

    private func runOCR() {
        guard let base = canvas?.image else { return }
        let screen = panel?.screen
        close()
        Task { @MainActor in
            do {
                let text = try await TextOCR.recognize(base)
                Clip.copy(text)
                HUDToast.shared.show("已识别并复制 \(text.count) 字", on: screen)
            } catch {
                HUDToast.shared.show("未识别到文字", on: screen)
            }
        }
    }

    private func pin() {
        guard let image = rendered() else { close(); return }
        let screen = panel?.screen ?? Displays.underMouse()
        close()
        PinController.shared.pinCentered(image, on: screen)
    }

    private func copy() {
        guard let image = rendered() else { close(); return }
        close()
        DispatchQueue.global(qos: .userInitiated).async {
            guard let data = Clip.pngData(from: image) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Clip.copy(pngData: data)
                    HUDToast.shared.show("已复制到剪贴板")
                }
            }
        }
    }

    private func save() {
        guard let image = rendered() else { close(); return }
        close()
        DispatchQueue.global(qos: .userInitiated).async {
            guard let url = Storage.save(image) else { return }
            let thumb = Thumbnailer.make(from: image, maxPixel: 560, cacheFor: url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Shelf.shared.insert(url, thumb: thumb)
                    Shelf.shared.flash()
                }
            }
        }
    }

    private func done() {
        guard let image = rendered() else { close(); return }
        close()
        let autoCopy = Prefs.autoCopy
        DispatchQueue.global(qos: .userInitiated).async {
            let pngData = (autoCopy || Prefs.format == .png) ? Clip.pngData(from: image) : nil
            if autoCopy, let pngData {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { Clip.copy(pngData: pngData) }
                }
            }
            let url = Storage.save(image, preEncodedPNG: pngData)
            let thumb = url.flatMap { Thumbnailer.make(from: image, maxPixel: 560, cacheFor: $0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let url { Shelf.shared.insert(url, thumb: thumb) }
                    Shelf.shared.flash()
                }
            }
        }
    }

    func close() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        panel?.orderOut(nil)
        panel = nil
        canvas = nil
        toolbar = nil
    }
}

private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}

final class EditorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - Toolbar

final class AnnotationToolbar: NSView {
    var onTool: ((AnnotationTool?) -> Void)?
    var onColor: ((NSColor) -> Void)?
    var onWidth: ((CGFloat) -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onOCR: (() -> Void)?
    var onPin: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onDone: (() -> Void)?

    private let tools = NSSegmentedControl()
    private let widths = NSSegmentedControl()
    private var dots: [ColorDotButton] = []
    private var undoButton: NSButton!
    private var redoButton: NSButton!
    private var actionButtons: [NSButton] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.18, alpha: 1).cgColor
        layer?.cornerRadius = 10

        tools.segmentStyle = .texturedRounded
        tools.trackingMode = .selectOne
        for tool in AnnotationTool.toolbarOrder {
            tools.segmentCount += 1
            let index = tools.segmentCount - 1
            if let image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.title) {
                tools.setImage(image, forSegment: index)
            } else {
                tools.setLabel(tool.title, forSegment: index)
            }
            tools.setWidth(30, forSegment: index)
            tools.setToolTip("\(tool.title) (\(tool.key.uppercased()))", forSegment: index)
        }
        tools.selectedSegment = 0
        tools.target = self
        tools.action = #selector(toolChanged)
        addSubview(tools)

        for (index, colour) in AnnotationPalette.colors.enumerated() {
            let dot = ColorDotButton(color: colour)
            dot.tag = index
            dot.isSelectedDot = index == 0
            dot.target = self
            dot.action = #selector(colourChanged(_:))
            addSubview(dot)
            dots.append(dot)
        }

        widths.segmentStyle = .texturedRounded
        widths.trackingMode = .selectOne
        for (index, width) in AnnotationPalette.widths.enumerated() {
            widths.segmentCount += 1
            widths.setLabel(String(Int(width)), forSegment: index)
            widths.setWidth(24, forSegment: index)
        }
        widths.selectedSegment = 1
        widths.target = self
        widths.action = #selector(widthChanged)
        addSubview(widths)

        undoButton = makeButton("撤销", #selector(undo))
        redoButton = makeButton("重做", #selector(redo))
        addSubview(undoButton)
        addSubview(redoButton)
        addSubview(makeButton("识字", #selector(ocr)))
        addSubview(makeButton("贴图", #selector(pin)))
        addSubview(makeButton("复制", #selector(copyAll)))
        addSubview(makeButton("保存", #selector(saveAll)))
        let doneBtn = makeButton("完成", #selector(done))
        doneBtn.bezelColor = .systemBlue
        addSubview(doneBtn)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func select(_ tool: AnnotationTool?) {
        if let tool, let idx = AnnotationTool.toolbarOrder.firstIndex(of: tool) {
            tools.selectedSegment = idx
        } else {
            tools.selectedSegment = -1
        }
    }

    func updateHistoryState(canUndo: Bool, canRedo: Bool) {
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
    }

    private func makeButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11, weight: .medium)
        actionButtons.append(button)
        return button
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        var x: CGFloat = 8

        let toolsW = CGFloat(AnnotationTool.toolbarOrder.count) * 30
        tools.frame = NSRect(x: x, y: (height - 24) / 2, width: toolsW, height: 24)
        x = tools.frame.maxX + 8

        for dot in dots {
            dot.frame = NSRect(x: x, y: (height - 18) / 2, width: 18, height: 18)
            x += 20
        }
        x += 6

        widths.frame = NSRect(x: x, y: (height - 24) / 2, width: 3 * 24, height: 24)

        var right = bounds.width - 8
        for button in actionButtons.reversed() {
            button.sizeToFit()
            let width = max(40, button.frame.width + 6)
            button.frame = NSRect(x: right - width, y: (height - 22) / 2, width: width, height: 22)
            right = button.frame.minX - 4
        }
    }

    @objc private func toolChanged() {
        let idx = tools.selectedSegment
        guard idx >= 0, idx < AnnotationTool.toolbarOrder.count else {
            onTool?(nil)
            return
        }
        onTool?(AnnotationTool.toolbarOrder[idx])
    }

    @objc private func colourChanged(_ sender: ColorDotButton) {
        for dot in dots { dot.isSelectedDot = dot === sender }
        onColor?(sender.color)
    }

    @objc private func widthChanged() {
        let index = max(0, min(AnnotationPalette.widths.count - 1, widths.selectedSegment))
        onWidth?(AnnotationPalette.widths[index])
    }

    @objc private func undo() { onUndo?() }
    @objc private func redo() { onRedo?() }
    @objc private func ocr() { onOCR?() }
    @objc private func pin() { onPin?() }
    @objc private func copyAll() { onCopy?() }
    @objc private func saveAll() { onSave?() }
    @objc private func done() { onDone?() }
}

final class ColorDotButton: NSButton {
    let color: NSColor
    var isSelectedDot = false {
        didSet { needsDisplay = true }
    }

    init(color: NSColor) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 2.5
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset))
        color.setFill()
        circle.fill()
        (isSelectedDot ? NSColor.white : NSColor.white.withAlphaComponent(0.3)).setStroke()
        circle.lineWidth = isSelectedDot ? 2.2 : 1
        circle.stroke()
    }
}
