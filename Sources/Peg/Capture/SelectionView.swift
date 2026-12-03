import AppKit

/// Transparent overlay sitting above the GPU-cached frozen screen: dimming,
/// live selection with 8 resize handles, inline annotations, action bar,
/// and a real-pixel magnifier.
final class SelectionView: NSView, NSTextViewDelegate {
    private(set) var shot: Shot
    private var sampler: PixelSampler?
    weak var session: SnipSession?

    private var cursor: CGPoint?
    var demoCursor: CGPoint?
    private var activeCursor: CGPoint? { cursor ?? demoCursor }

    private let dim = NSColor.black.withAlphaComponent(0.38)
    private let accent = FrameStyle.accent

    private var consumedClick = false
    private var textEditor: NSTextView?
    var currentTextEditor: NSTextView? { textEditor }
    private var textAnchor: CGPoint = .zero
    private var textWrapWidth: CGFloat = 460
    private var editingShapeID: UUID?

    private var movingShapeID: UUID?
    private var movingShapeLast: CGPoint = .zero
    private var captionHoverID: UUID?

    private var toast: String?
    private var toastWork: DispatchWorkItem?

    /// Lazy per-effect preview bitmaps so mosaic doesn't pay for Gaussian blur
    /// and vice versa. Cleared automatically when switching history frames.
    private var mosaicPreview: CGImage?
    private var blurPreview: CGImage?

    private enum Handle {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }
    private enum Grab {
        case move(CGRect)
        case resize(Handle, CGRect)
    }
    private var grab: Grab?
    private var grabStart: CGPoint = .zero

    init(shot: Shot, sampler: PixelSampler?) {
        self.shot = shot
        self.sampler = sampler
        super.init(frame: NSRect(origin: .zero, size: shot.screen.frame.size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func replaceShot(_ newShot: Shot, sampler newSampler: PixelSampler?) {
        shot = newShot
        sampler = newSampler
        mosaicPreview = nil
        blurPreview = nil
        needsDisplay = true
    }

    // MARK: - View plumbing

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self,
                                       userInfo: nil))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private func takeFocus() {
        guard let window, textEditor == nil else { return }
        if !window.isKeyWindow { window.makeKey() }
        if window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
    }

    // MARK: - Events

    override func mouseMoved(with event: NSEvent) {
        takeFocus()
        followPointer(convert(event.locationInWindow, from: nil))
    }

    func followPointer(_ point: CGPoint) {
        if let prev = cursor, abs(prev.x - point.x) < 0.25, abs(prev.y - point.y) < 0.25 {
            return
        }
        cursor = point
        session?.updateHover(on: shot.screen, at: point)
        updateHoverAndCursor()
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        takeFocus()
    }

    override func mouseExited(with event: NSEvent) {
        cursor = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        takeFocus()
        let point = convert(event.locationInWindow, from: nil)
        cursor = point

        if let selection = session?.selection(on: shot.screen), session?.mode == .markup {
            let items = barItems(for: selection)
            for item in items where item.rect.contains(point) {
                DebugLog.log("bar hit: \(item.title)")
                perform(item.action)
                return
            }

            let captionsAreTargets = session?.tool == nil || session?.tool == .text

            // Double click re-opens a caption for editing.
            if captionsAreTargets, event.clickCount >= 2,
               let targetID = session?.textShapeID(at: point, imageSize: bounds.size) {
                commitPendingText()
                consumedClick = true
                session?.select(targetID)
                editExistingText(id: targetID)
                return
            }
            // Single click picks up a caption for dragging.
            if captionsAreTargets,
               let targetID = session?.textShapeID(at: point, imageSize: bounds.size) {
                commitPendingText()
                consumedClick = true
                session?.select(targetID)
                session?.beginMoveShape()
                movingShapeID = targetID
                movingShapeLast = point
                captionHoverID = nil
                NSCursor.closedHand.set()
                needsDisplay = true
                return
            }

            // Resize handles (4 corners + 4 edges) when no tool is active.
            if session?.tool == nil, let handle = handle(at: point, in: selection) {
                commitPendingText()
                grab = .resize(handle, selection)
                grabStart = point
                consumedClick = true
                return
            }

            // Select and drag any other existing mark when no tool is active.
            if session?.tool == nil,
               let targetID = session?.shapeID(at: point, imageSize: bounds.size) {
                commitPendingText()
                session?.select(targetID)
                session?.beginMoveShape()
                consumedClick = true
                movingShapeID = targetID
                movingShapeLast = point
                NSCursor.closedHand.set()
                needsDisplay = true
                return
            }

            // Inside the selection with no tool active: double-click commits
            // straight to clipboard; drag moves the selection box.
            if session?.tool == nil, selection.contains(point) {
                commitPendingText()
                session?.select(nil)
                if event.clickCount >= 2 {
                    consumedClick = true
                    session?.commit(.copyAndSave)
                    return
                }
                grab = .move(selection)
                grabStart = point
                consumedClick = true
                NSCursor.closedHand.set()
                return
            }

            // Active annotation tool owns the click.
            if let tool = session?.tool {
                if tool == .text {
                    consumedClick = true
                    beginText(at: clamped(point, into: selection))
                } else if tool == .number {
                    commitPendingText()
                    consumedClick = true
                    session?.addNumber(at: point)
                } else {
                    commitPendingText()
                    session?.beginShape(at: point)
                }
                return
            }
        }

        if let rect = session?.selection(on: shot.screen), rect.contains(point) {
            if event.clickCount >= 2 {
                session?.commit(.copyAndSave)
            }
            return
        }

        commitPendingText()
        session?.select(nil)
        session?.mouseDown(on: shot.screen, at: point)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        cursor = point

        if let grab {
            let dx = point.x - grabStart.x
            let dy = point.y - grabStart.y
            let limit = bounds
            switch grab {
            case .move(let start):
                let moved = start.offsetBy(dx: dx, dy: dy)
                let x = min(max(moved.minX, limit.minX), max(limit.minX, limit.maxX - moved.width))
                let y = min(max(moved.minY, limit.minY), max(limit.minY, limit.maxY - moved.height))
                session?.setSelection(CGRect(x: x, y: y, width: moved.width, height: moved.height))
            case .resize(let handle, let start):
                var minX = start.minX, maxX = start.maxX
                var minY = start.minY, maxY = start.maxY
                let cx = min(max(point.x, limit.minX), limit.maxX)
                let cy = min(max(point.y, limit.minY), limit.maxY)
                switch handle {
                case .topLeft:     minX = cx; minY = cy
                case .top:         minY = cy
                case .topRight:    maxX = cx; minY = cy
                case .right:       maxX = cx
                case .bottomRight: maxX = cx; maxY = cy
                case .bottom:      maxY = cy
                case .bottomLeft:  minX = cx; maxY = cy
                case .left:        minX = cx
                }
                let minSize: CGFloat = 16
                if maxX - minX < minSize {
                    if handle == .topLeft || handle == .left || handle == .bottomLeft {
                        minX = maxX - minSize
                    } else {
                        maxX = minX + minSize
                    }
                }
                if maxY - minY < minSize {
                    if handle == .topLeft || handle == .top || handle == .topRight {
                        minY = maxY - minSize
                    } else {
                        maxY = minY + minSize
                    }
                }
                session?.setSelection(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
            }
            needsDisplay = true
            return
        }

        if let id = movingShapeID {
            session?.moveShape(id: id, by: CGSize(width: point.x - movingShapeLast.x,
                                                  height: point.y - movingShapeLast.y))
            movingShapeLast = point
            needsDisplay = true
            return
        }

        if consumedClick { return }
        if session?.isDrafting == true {
            session?.updateShape(to: point, constrained: event.modifierFlags.contains(.shift))
            needsDisplay = true
            return
        }
        session?.mouseDragged(on: shot.screen, at: point)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        cursor = point
        if grab != nil {
            grab = nil
            consumedClick = false
            updateHoverAndCursor()
            needsDisplay = true
            return
        }
        if movingShapeID != nil {
            movingShapeID = nil
            consumedClick = false
            updateHoverAndCursor()
            needsDisplay = true
            return
        }
        if consumedClick {
            consumedClick = false
            return
        }
        if session?.isDrafting == true {
            session?.endShape()
            needsDisplay = true
            return
        }
        session?.mouseUp(on: shot.screen, at: point)
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        session?.cancel()
    }

    private func clamped(_ point: CGPoint, into rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, rect.minX + 4), max(rect.minX + 4, rect.maxX - 40)),
                y: min(max(point.y, rect.minY + 4), max(rect.minY + 4, rect.maxY - 30)))
    }

    override func scrollWheel(with event: NSEvent) {
        guard session?.mode == .markup else {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        if let editor = textEditor {
            session?.adjustSize(delta > 0 ? 1 : -1)
            if let size = session?.textSize {
                applyFont(size: size, to: editor)
                growText()
            }
            needsDisplay = true
            return
        }
        guard session?.tool != nil || session?.selectedShapeID != nil else {
            super.scrollWheel(with: event)
            return
        }
        session?.adjustSize(delta > 0 ? 1 : -1)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Bare `c` / `⇧c` copies colour under cursor; `⌘C` passes through to
        // SnipSession to copy the screenshot!
        if textEditor == nil, event.keyCode == 8, mods.subtracting(.shift).isEmpty {
            copyColourUnderPointer(shift: mods.contains(.shift))
            return
        }
        if textEditor == nil, (event.keyCode == 51 || event.keyCode == 117) {
            session?.deleteSelected()
            needsDisplay = true
            return
        }
        if session?.keyDown(event) == true { return }
        super.keyDown(with: event)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        // The frozen screen lives in the GPU-backed FrozenBackdropView below;
        // we only paint a single even-odd dim overlay plus lightweight vectors.
        let selection = session?.selection(on: shot.screen)
        let hover: CGRect? = selection == nil
            ? session?.windowHover.flatMap { ($0.width > 8 && $0.height > 8) ? $0 : nil }
            : nil

        let dimPath = NSBezierPath(rect: bounds)
        if let hole = selection ?? hover {
            dimPath.append(NSBezierPath(rect: hole))
            dimPath.windingRule = .evenOdd
        }
        dim.setFill()
        dimPath.fill()

        if let selection {
            drawMarks()
            if let id = session?.selectedShapeID, editingShapeID == nil,
               let rect = session?.bounds(of: id, imageSize: bounds.size) {
                drawObjectBox(rect.insetBy(dx: -6, dy: -5))
            }
            if let id = captionHoverID, id != session?.selectedShapeID,
               let rect = session?.textRect(for: id, imageSize: bounds.size) {
                let outline = NSBezierPath(rect: rect.insetBy(dx: -5, dy: -4))
                outline.lineWidth = 1
                outline.setLineDash([4, 3], count: 2, phase: 0)
                accent.withAlphaComponent(0.9).setStroke()
                outline.stroke()
            }
            FrameStyle.draw(in: selection)
            drawHandles(in: selection)
            drawSizeLabel(for: selection)
            if session?.mode == .markup {
                drawActionBar(for: selection)
            }
        } else if let hover {
            let path = NSBezierPath(roundedRect: hover.insetBy(dx: -1, dy: -1), xRadius: 3, yRadius: 3)
            path.lineWidth = 2.5
            accent.withAlphaComponent(0.95).setStroke()
            path.stroke()
            drawSizeLabel(for: hover)
            drawCrosshair()
        } else {
            drawCrosshair()
        }

        if let toast {
            drawToast(toast)
        }

        if activeCursor != nil, session?.tool == nil, textEditor == nil,
           grab == nil, movingShapeID == nil,
           session?.allowsMagnifier(on: shot.screen) != false {
            drawMagnifier()
        }
    }

    private func drawSizeLabel(for rect: CGRect) {
        let w = Int((rect.width * shot.scale).rounded())
        let h = Int((rect.height * shot.scale).rounded())
        let text = "\(w) × \(h)"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let padding = NSSize(width: 8, height: 4)
        var origin = CGPoint(x: rect.minX, y: rect.minY - size.height - padding.height * 2 - 6)
        if origin.y < 4 { origin.y = rect.minY + 6 }
        origin.x = max(4, min(origin.x, bounds.maxX - size.width - padding.width * 2 - 4))

        let box = CGRect(x: origin.x, y: origin.y,
                         width: size.width + padding.width * 2,
                         height: size.height + padding.height * 2)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + padding.width, y: box.minY + padding.height),
                                withAttributes: attributes)
    }

    private func drawCrosshair() {
        guard let cursor = activeCursor else { return }
        let line = NSBezierPath()
        line.lineWidth = 0.5
        line.move(to: CGPoint(x: 0, y: cursor.y + 0.25))
        line.line(to: CGPoint(x: bounds.maxX, y: cursor.y + 0.25))
        line.move(to: CGPoint(x: cursor.x + 0.25, y: 0))
        line.line(to: CGPoint(x: cursor.x + 0.25, y: bounds.maxY))
        NSColor.white.withAlphaComponent(0.55).setStroke()
        line.stroke()
    }

    // MARK: - Action bar

    enum BarAction: Equatable {
        case tool(AnnotationTool)
        case undo
        case redo
        case ocr
        case copy
        case pin
        case scroll
        case colour
        case sizeStep(CGFloat)
        case noop
    }

    struct BarItem {
        let rect: CGRect
        let symbol: String
        let title: String
        let action: BarAction
        var value: String?
        var disabled: Bool = false
    }

    private var barHover: Int = -1
    private static var symbolCache: [String: NSImage] = [:]

    static let palette: [(String, NSColor)] = [
        ("红", .systemRed), ("橙", .systemOrange), ("黄", .systemYellow),
        ("绿", .systemGreen), ("蓝", .systemBlue), ("紫", .systemPurple),
        ("白", .white), ("黑", .black)
    ]

    private struct BarSpec {
        let symbol: String
        let title: String
        let action: BarAction
        let width: CGFloat
        var value: String? = nil
        var disabled: Bool = false
        var leadingSeparator: Bool = false
    }

    private func specs() -> [BarSpec] {
        var list: [BarSpec] = AnnotationTool.toolbarOrder.map { tool in
            BarSpec(symbol: tool.symbol, title: tool.title, action: .tool(tool), width: 32)
        }
        list.append(BarSpec(symbol: "minus", title: "变细 / 变小 [", action: .sizeStep(-1), width: 26, leadingSeparator: true))
        list.append(BarSpec(symbol: "", title: "当前大小", action: .noop, width: 54, value: session?.activeSizeLabel ?? "粗细 4"))
        list.append(BarSpec(symbol: "plus", title: "变粗 / 变大 ]", action: .sizeStep(1), width: 26))
        list.append(BarSpec(symbol: "circle.fill", title: "颜色", action: .colour, width: 30))

        list.append(BarSpec(symbol: "arrow.uturn.backward", title: "撤销 ⌘Z", action: .undo, width: 30,
                            disabled: session?.canUndo != true, leadingSeparator: true))
        list.append(BarSpec(symbol: "arrow.uturn.forward", title: "重做 ⇧⌘Z", action: .redo, width: 30,
                            disabled: session?.canRedo != true))

        list.append(BarSpec(symbol: "text.viewfinder", title: "识别文字 E", action: .ocr, width: 32, leadingSeparator: true))
        list.append(BarSpec(symbol: "pin", title: "贴到屏幕 P", action: .pin, width: 32))
        list.append(BarSpec(symbol: "arrow.up.and.down", title: "长截图 L", action: .scroll, width: 32))
        list.append(BarSpec(symbol: "checkmark", title: "完成 ⏎ 或 ⌘C", action: .copy, width: 58, value: "完成"))
        return list
    }

    func barItems(for selection: CGRect) -> [BarItem] {
        barLayout(for: selection).items
    }

    private func barLayout(for selection: CGRect) -> (background: CGRect, items: [BarItem], separators: [CGFloat]) {
        let buttonHeight: CGFloat = 30
        let gap: CGFloat = 2
        let sidePadding: CGFloat = 6
        let sepSpace: CGFloat = 10
        let all = specs()
        let sepCount = all.filter(\.leadingSeparator).count
        let total = all.reduce(0) { $0 + $1.width }
            + CGFloat(max(0, all.count - 1)) * gap
            + CGFloat(sepCount) * sepSpace
            + sidePadding * 2
        let height = buttonHeight + 10

        var origin = CGPoint(x: selection.midX - total / 2, y: selection.maxY + 10)
        if origin.y + height > bounds.maxY - 4 {
            origin.y = selection.minY - height - 10
        }
        if origin.y < 4 {
            origin.y = min(selection.maxY - height - 8, bounds.maxY - height - 8)
        }
        origin.y = max(4, min(origin.y, bounds.maxY - height - 4))
        origin.x = max(4, min(origin.x, bounds.maxX - total - 4))

        var items: [BarItem] = []
        var separators: [CGFloat] = []
        items.reserveCapacity(all.count)
        var x = origin.x + sidePadding
        for spec in all {
            if spec.leadingSeparator {
                separators.append(x + sepSpace / 2 - gap / 2)
                x += sepSpace
            }
            items.append(BarItem(rect: CGRect(x: x, y: origin.y + 5, width: spec.width, height: buttonHeight),
                                 symbol: spec.symbol,
                                 title: spec.title,
                                 action: spec.action,
                                 value: spec.value,
                                 disabled: spec.disabled))
            x += spec.width + gap
        }
        let background = CGRect(x: origin.x, y: origin.y, width: total, height: height)
        return (background, items, separators)
    }

    private func drawMarks() {
        guard let session, !session.visibleShapes.isEmpty else { return }
        let needsMosaic = session.visibleShapes.contains { $0.tool == .mosaic }
        let needsBlur = session.visibleShapes.contains { $0.tool == .blur }
        if needsMosaic, mosaicPreview == nil {
            mosaicPreview = AnnotationRenderer.makeMosaic(shot.image)
        }
        if needsBlur, blurPreview == nil {
            blurPreview = AnnotationRenderer.makeBlur(shot.image)
        }

        let space = DrawSpace(scale: 1, flipped: true, height: bounds.height)
        for shape in session.visibleShapes {
            AnnotationRenderer.draw(shape, space: space,
                                    mosaic: needsMosaic ? mosaicPreview : nil,
                                    blurred: needsBlur ? blurPreview : nil,
                                    imageSize: bounds.size,
                                    isPreview: true)
        }
    }

    // MARK: - Inline text

    private func editExistingText(id: UUID) {
        guard let shape = session?.shape(withID: id) else { return }
        session?.textSize = shape.fontSize
        editingShapeID = id
        session?.suppressedShapeID = id
        beginText(at: shape.start, text: shape.text, existingWidth: shape.textWidth > 0 ? shape.textWidth : nil)
    }

    private func beginText(at point: CGPoint, text: String = "", existingWidth: CGFloat? = nil) {
        endText(commit: true)
        let size = session?.textSize ?? 26
        let width = existingWidth ?? min(max(120, bounds.width - point.x - 8), 460)
        textWrapWidth = width

        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        let storage = NSTextStorage()
        storage.addLayoutManager(layout)

        let origin = CGPoint(x: point.x.rounded(), y: point.y.rounded())
        let view = NSTextView(frame: NSRect(x: origin.x, y: origin.y,
                                            width: width.rounded(.down),
                                            height: ceil(size * 1.4)),
                              textContainer: container)
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.font = .systemFont(ofSize: size, weight: .semibold)
        view.textColor = session?.color ?? .systemRed
        view.insertionPointColor = session?.color ?? .systemRed
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.delegate = self
        view.string = text
        addSubview(view)
        textAnchor = origin
        textEditor = view
        session?.isEditingCaption = true
        if editingShapeID == nil { session?.select(nil) }

        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if window?.makeFirstResponder(view) != true {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let view = self.textEditor else { return }
                    self.window?.makeKeyAndOrderFront(nil)
                    self.window?.makeFirstResponder(view)
                }
            }
        }
        growText()
    }

    func commitPendingText() {
        endText(commit: true)
    }

    @objc private func commitText() {
        endText(commit: true)
        session?.commit(.copyAndSave)
    }

    private func endText(commit: Bool) {
        guard let view = textEditor else { return }
        let value = view.string
        let width = textWrapWidth
        let fontSize = session?.textSize ?? 26
        textEditor = nil
        session?.isEditingCaption = false
        view.removeFromSuperview()
        session?.suppressedShapeID = nil

        if let id = editingShapeID {
            editingShapeID = nil
            if commit {
                session?.updateText(id: id, with: value, fontSize: fontSize, textWidth: width)
            }
        } else if commit {
            session?.addText(value, at: textAnchor, textWidth: width)
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func copyColourUnderPointer(shift: Bool) {
        guard let point = activeCursor, let sampler else { return }
        let px = Int(point.x * shot.scale)
        let py = Int(point.y * shot.scale)
        guard let (r, g, b) = sampler.rgb(x: px, y: py) else { return }
        let text = shift
            ? "rgb(\(r), \(g), \(b))"
            : String(format: "#%02X%02X%02X", r, g, b)
        Clip.copy(text)
        showToast("已复制 \(text)")
        DebugLog.log("copy colour \(text)")
    }

    private func showToast(_ text: String) {
        toast = text
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.toast = nil
                self?.needsDisplay = true
            }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
        needsDisplay = true
    }

    private func applyFont(size: CGFloat, to editor: NSTextView) {
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        editor.font = font
        let whole = NSRange(location: 0, length: editor.textStorage?.length ?? 0)
        editor.textStorage?.addAttribute(.font, value: font, range: whole)
        editor.typingAttributes = [
            .font: font,
            .foregroundColor: session?.color ?? .systemRed
        ]
    }

    private func growText() {
        guard let view = textEditor, let layout = view.layoutManager,
              let container = view.textContainer else { return }
        layout.ensureLayout(for: container)
        let needed = ceil(max(view.font?.pointSize ?? 26, layout.usedRect(for: container).height))
        guard abs(view.frame.height - needed) > 0.5 else { return }
        view.frame = NSRect(x: view.frame.origin.x.rounded(),
                            y: view.frame.origin.y.rounded(),
                            width: view.frame.width.rounded(.down),
                            height: needed)
        view.needsDisplay = true
        needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        growText()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift) || flags.contains(.option) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                growText()
                return true
            }
            commitText()
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            textView.insertNewlineIgnoringFieldEditor(nil)
            growText()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            endText(commit: false)
            return true
        default:
            return false
        }
    }

    // MARK: - 8 Resize Handles & Cursors

    private func handle(at point: CGPoint, in rect: CGRect) -> Handle? {
        let corners: [(Handle, CGPoint)] = [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY))
        ]
        for (h, c) in corners where abs(point.x - c.x) <= 10 && abs(point.y - c.y) <= 10 {
            return h
        }
        let edgePad: CGFloat = 7
        if abs(point.y - rect.minY) <= edgePad, point.x > rect.minX + 10, point.x < rect.maxX - 10 { return .top }
        if abs(point.y - rect.maxY) <= edgePad, point.x > rect.minX + 10, point.x < rect.maxX - 10 { return .bottom }
        if abs(point.x - rect.minX) <= edgePad, point.y > rect.minY + 10, point.y < rect.maxY - 10 { return .left }
        if abs(point.x - rect.maxX) <= edgePad, point.y > rect.minY + 10, point.y < rect.maxY - 10 { return .right }
        return nil
    }

    private func cursor(for handle: Handle) -> NSCursor {
        switch handle {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        case .topLeft, .bottomRight, .topRight, .bottomLeft: return .crosshair
        }
    }

    private func drawObjectBox(_ rect: CGRect) {
        let outline = NSBezierPath(rect: rect)
        outline.lineWidth = 1.2
        outline.setLineDash([5, 3], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(0.95).setStroke()
        outline.stroke()
        for centre in [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)] {
            let dot = CGRect(x: centre.x - 3, y: centre.y - 3, width: 6, height: 6)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: dot).fill()
            accent.setStroke()
            let ring = NSBezierPath(ovalIn: dot)
            ring.lineWidth = 1.2
            ring.stroke()
        }
    }

    private func drawHandles(in rect: CGRect) {
        var centres: [CGPoint] = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY)
        ]
        if rect.width >= 48 {
            centres.append(CGPoint(x: rect.midX, y: rect.minY))
            centres.append(CGPoint(x: rect.midX, y: rect.maxY))
        }
        if rect.height >= 48 {
            centres.append(CGPoint(x: rect.minX, y: rect.midY))
            centres.append(CGPoint(x: rect.maxX, y: rect.midY))
        }
        for centre in centres {
            let box = CGRect(x: centre.x - 3.5, y: centre.y - 3.5, width: 7, height: 7)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2).fill()
            accent.setStroke()
            let edge = NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2)
            edge.lineWidth = 1.5
            edge.stroke()
        }
    }

    private func drawActionBar(for selection: CGRect) {
        guard selection.width > 24, selection.height > 24 else { return }
        let layout = barLayout(for: selection)
        let background = layout.background
        let items = layout.items

        NSColor(calibratedWhite: 0.10, alpha: 0.90).setFill()
        NSBezierPath(roundedRect: background, xRadius: 9, yRadius: 9).fill()
        NSColor.white.withAlphaComponent(0.12).setStroke()
        let border = NSBezierPath(roundedRect: background.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        border.lineWidth = 1
        border.stroke()

        for (index, item) in items.enumerated() {
            let isActive: Bool = {
                if case .tool(let tool) = item.action { return session?.tool == tool }
                return false
            }()
            if isActive {
                accent.withAlphaComponent(0.88).setFill()
                NSBezierPath(roundedRect: item.rect, xRadius: 6, yRadius: 6).fill()
            } else if case .copy = item.action {
                accent.withAlphaComponent(index == barHover ? 1.0 : 0.85).setFill()
                NSBezierPath(roundedRect: item.rect, xRadius: 6, yRadius: 6).fill()
            } else if index == barHover, item.action != .noop, !item.disabled {
                NSColor.white.withAlphaComponent(0.16).setFill()
                NSBezierPath(roundedRect: item.rect, xRadius: 6, yRadius: 6).fill()
            }

            if case .colour = item.action {
                let side: CGFloat = 14
                let dot = CGRect(x: item.rect.midX - side / 2, y: item.rect.midY - side / 2, width: side, height: side)
                (session?.color ?? .systemRed).setFill()
                NSBezierPath(ovalIn: dot).fill()
                NSColor.white.withAlphaComponent(0.75).setStroke()
                let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -0.5, dy: -0.5))
                ring.lineWidth = 1
                ring.stroke()
                continue
            }
            if let value = item.value {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.95)
                ]
                let size = (value as NSString).size(withAttributes: attributes)
                (value as NSString).draw(at: CGPoint(x: item.rect.midX - size.width / 2,
                                                     y: item.rect.midY - size.height / 2),
                                         withAttributes: attributes)
            } else if let image = Self.symbol(item.symbol) {
                let size = image.size
                let dest = CGRect(x: item.rect.midX - size.width / 2,
                                  y: item.rect.midY - size.height / 2,
                                  width: size.width,
                                  height: size.height)
                image.draw(in: dest, from: .zero, operation: .sourceOver,
                           fraction: item.disabled ? 0.35 : 1.0,
                           respectFlipped: true, hints: nil)
            }
        }

        for sepX in layout.separators {
            let line = NSBezierPath()
            line.move(to: CGPoint(x: sepX, y: background.minY + 7))
            line.line(to: CGPoint(x: sepX, y: background.maxY - 7))
            line.lineWidth = 1
            NSColor.white.withAlphaComponent(0.16).setStroke()
            line.stroke()
        }

        if barHover >= 0, barHover < items.count {
            drawTooltip(for: items[barHover], bar: background)
        }
    }

    private func showPalette() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (name, colour) in Self.palette {
            let item = NSMenuItem(title: name, action: #selector(chooseColour(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = colour
            item.image = Self.swatch(colour)
            if session?.color == colour { item.state = .on }
            menu.addItem(item)
        }
        let anchor = NSPoint(x: cursor?.x ?? bounds.midX, y: (cursor?.y ?? bounds.midY) + 4)
        menu.popUp(positioning: nil, at: anchor, in: self)
    }

    @objc private func chooseColour(_ sender: NSMenuItem) {
        guard let colour = sender.representedObject as? NSColor else { return }
        session?.setColor(colour)
        if let editor = textEditor {
            applyFont(size: session?.textSize ?? 26, to: editor)
            editor.textColor = colour
            editor.insertionPointColor = colour
        }
        needsDisplay = true
    }

    static func swatch(_ colour: NSColor) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size)
        image.lockFocus()
        let rect = NSRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
        colour.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
        NSColor.black.withAlphaComponent(0.25).setStroke()
        let edge = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        edge.lineWidth = 1
        edge.stroke()
        image.unlockFocus()
        return image
    }

    private func drawTooltip(for item: BarItem, bar: CGRect) {
        var label = item.title
        if case .tool(let tool) = item.action {
            label += "　\(tool.key.uppercased())"
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let text = label as NSString
        let size = text.size(withAttributes: attributes)
        let padding = NSSize(width: 8, height: 5)
        let bubbleSize = NSSize(width: size.width + padding.width * 2,
                                height: size.height + padding.height * 2)
        var origin = CGPoint(x: item.rect.midX - bubbleSize.width / 2,
                             y: bar.minY - bubbleSize.height - 6)
        if origin.y < 4 { origin.y = bar.maxY + 6 }
        origin.x = max(4, min(origin.x, bounds.maxX - bubbleSize.width - 4))
        let bubble = CGRect(origin: origin, size: bubbleSize)
        NSColor(calibratedWhite: 0.05, alpha: 0.95).setFill()
        NSBezierPath(roundedRect: bubble, xRadius: 5, yRadius: 5).fill()
        text.draw(at: CGPoint(x: bubble.minX + padding.width, y: bubble.minY + padding.height),
                  withAttributes: attributes)
    }

    private func updateHoverAndCursor() {
        var next = -1
        let selection = session?.selection(on: shot.screen)
        if let selection, session?.mode == .markup, let point = cursor {
            for (index, item) in barItems(for: selection).enumerated() where item.rect.contains(point) {
                next = index
            }
        }
        var caption: UUID?
        if next < 0, session?.mode == .markup, let point = cursor, movingShapeID == nil, grab == nil {
            if session?.tool == nil || session?.tool == .text {
                caption = session?.textShapeID(at: point, imageSize: bounds.size)
            }
        }
        if next != barHover || caption != captionHoverID {
            barHover = next
            captionHoverID = caption
            needsDisplay = true
        }

        // Context-sensitive cursor updates.
        if next >= 0 {
            NSCursor.arrow.set()
        } else if caption != nil {
            NSCursor.openHand.set()
        } else if let selection, let point = cursor, session?.mode == .markup, session?.tool == nil {
            if let h = handle(at: point, in: selection) {
                cursor(for: h).set()
            } else if session?.shapeID(at: point, imageSize: bounds.size) != nil || selection.contains(point) {
                NSCursor.openHand.set()
            } else {
                NSCursor.crosshair.set()
            }
        } else if session?.tool == .text {
            NSCursor.iBeam.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    private func perform(_ action: BarAction) {
        consumedClick = true
        commitPendingText()
        switch action {
        case .tool(let tool):
            DebugLog.log("perform tool=\(tool)")
            session?.setTool(session?.tool == tool ? nil : tool)
            needsDisplay = true
        case .undo: session?.undo()
        case .redo: session?.redo()
        case .ocr: session?.commit(.ocr)
        case .copy: session?.commit(.copyAndSave)
        case .pin: session?.commit(.pin)
        case .scroll: session?.beginScrollFromBar()
        case .colour: showPalette()
        case .sizeStep(let step): session?.adjustSize(step)
        case .noop: break
        }
    }

    private static func symbol(_ name: String) -> NSImage? {
        if let cached = symbolCache[name] { return cached }
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            DebugLog.log("missing symbol: \(name)")
            return nil
        }
        let config = NSImage.SymbolConfiguration(paletteColors: [.white])
            .applying(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular))
        guard let configured = base.withSymbolConfiguration(config) else { return nil }
        symbolCache[name] = configured
        return configured
    }

    private func drawToast(_ text: String) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let padding = NSSize(width: 10, height: 6)
        let bubble = CGRect(x: bounds.midX - (size.width + padding.width * 2) / 2,
                            y: bounds.minY + 120,
                            width: size.width + padding.width * 2,
                            height: size.height + padding.height * 2)
        NSColor.black.withAlphaComponent(0.82).setFill()
        NSBezierPath(roundedRect: bubble, xRadius: 7, yRadius: 7).fill()
        (text as NSString).draw(at: CGPoint(x: bubble.minX + padding.width,
                                            y: bubble.minY + padding.height),
                                withAttributes: attributes)
    }

    private func drawMagnifier() {
        guard let cursor = activeCursor, let sampler else { return }

        let sourceWidth: CGFloat = 17
        let sourceHeight: CGFloat = 11
        let zoom: CGFloat = 8
        let gridSize = NSSize(width: sourceWidth * zoom, height: sourceHeight * zoom)

        let px = Int(cursor.x * shot.scale)
        let py = Int(cursor.y * shot.scale)
        let colour = sampler.rgb(x: px, y: py)

        let hex = colour.map { String(format: "#%02X%02X%02X", $0.0, $0.1, $0.2) } ?? "—"
        let label = "\(hex)  \(px), \(py)"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let labelSize = (label as NSString).size(withAttributes: attributes)

        let pad: CGFloat = 6
        let footerHeight: CGFloat = 24
        let swatchSize: CGFloat = 14
        let footerContentWidth = swatchSize + 7 + labelSize.width
        let cardWidth = max(gridSize.width, ceil(footerContentWidth)) + pad * 2
        let cardHeight = pad + gridSize.height + 6 + footerHeight + pad

        // Account for the full card dimensions (including hex + coordinates)
        // when flipping away from the right or bottom edge.
        var origin = CGPoint(x: cursor.x + 22, y: cursor.y + 22)
        if origin.x + cardWidth > bounds.maxX - 8 {
            origin.x = cursor.x - cardWidth - 22
        }
        if origin.y + cardHeight > bounds.maxY - 8 {
            origin.y = cursor.y - cardHeight - 22
        }
        origin.x = max(8, min(origin.x, bounds.maxX - cardWidth - 8))
        origin.y = max(8, min(origin.y, bounds.maxY - cardHeight - 8))

        let card = CGRect(origin: origin, size: NSSize(width: cardWidth, height: cardHeight))
        let box = CGRect(x: card.minX + (cardWidth - gridSize.width) / 2,
                         y: card.minY + pad,
                         width: gridSize.width,
                         height: gridSize.height)

        // Unified dark rounded capsule covering both the pixel grid and readout.
        NSColor(calibratedWhite: 0.08, alpha: 0.90).setFill()
        NSBezierPath(roundedRect: card, xRadius: 9, yRadius: 9).fill()
        NSColor.white.withAlphaComponent(0.14).setStroke()
        let cardBorder = NSBezierPath(roundedRect: card.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        cardBorder.lineWidth = 1
        cardBorder.stroke()

        let halfW = floor(sourceWidth / 2)
        let halfH = floor(sourceHeight / 2)
        let source = CGRect(x: CGFloat(px) - halfW,
                            y: CGFloat(py) - halfH,
                            width: sourceWidth,
                            height: sourceHeight)
            .intersection(CGRect(x: 0, y: 0,
                                 width: CGFloat(shot.image.width),
                                 height: CGFloat(shot.image.height)))
        if source.width > 0, source.height > 0,
           let crop = shot.image.cropping(to: source),
           let cg = NSGraphicsContext.current?.cgContext {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).addClip()
            cg.interpolationQuality = .none
            cg.translateBy(x: 0, y: box.minY + box.maxY)
            cg.scaleBy(x: 1, y: -1)
            cg.draw(crop, in: box)
            NSGraphicsContext.restoreGraphicsState()
        }

        // Crosshair + exact 1-pixel target square in the centre.
        let cross = NSBezierPath()
        cross.lineWidth = 1
        cross.move(to: CGPoint(x: box.midX, y: box.minY))
        cross.line(to: CGPoint(x: box.midX, y: box.maxY))
        cross.move(to: CGPoint(x: box.minX, y: box.midY))
        cross.line(to: CGPoint(x: box.maxX, y: box.midY))
        NSColor.white.withAlphaComponent(0.45).setStroke()
        cross.stroke()

        let centerPixel = CGRect(x: box.midX - zoom / 2, y: box.midY - zoom / 2, width: zoom, height: zoom)
        NSColor.white.withAlphaComponent(0.95).setStroke()
        let pixelOutline = NSBezierPath(rect: centerPixel.insetBy(dx: -0.5, dy: -0.5))
        pixelOutline.lineWidth = 1.2
        pixelOutline.stroke()

        // Swatch + hex + pixel coordinate inside the dark capsule footer.
        let footerY = box.maxY + 6 + (footerHeight - swatchSize) / 2
        let swatch = CGRect(x: card.minX + pad + 2, y: footerY, width: swatchSize, height: swatchSize)
        if let colour {
            let swatchColor: NSColor
            if let cg = CGColor(colorSpace: sampler.colorSpace,
                                components: [CGFloat(colour.0) / 255,
                                             CGFloat(colour.1) / 255,
                                             CGFloat(colour.2) / 255, 1]),
               let ns = NSColor(cgColor: cg) {
                swatchColor = ns
            } else {
                swatchColor = NSColor(srgbRed: CGFloat(colour.0) / 255,
                                      green: CGFloat(colour.1) / 255,
                                      blue: CGFloat(colour.2) / 255, alpha: 1)
            }
            swatchColor.setFill()
            NSBezierPath(roundedRect: swatch, xRadius: 3, yRadius: 3).fill()
            NSColor.white.withAlphaComponent(0.35).setStroke()
            NSBezierPath(roundedRect: swatch, xRadius: 3, yRadius: 3).stroke()
        }

        let labelY = box.maxY + 6 + (footerHeight - labelSize.height) / 2
        (label as NSString).draw(at: CGPoint(x: swatch.maxX + 7, y: labelY),
                                 withAttributes: attributes)
    }
}
