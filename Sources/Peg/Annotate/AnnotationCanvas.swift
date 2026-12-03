import AppKit

/// The image being marked up inside the standalone AnnotationEditor, with full
/// parity to inline markup: 9 tools (including numbered steps), Undo/Redo,
/// Shift-constrained shapes, multi-line text editing, and drag/select/delete.
final class AnnotationCanvas: NSView, NSTextViewDelegate {
    let image: CGImage
    /// Points per image pixel.
    let scale: CGFloat

    private(set) var shapes: [AnnotationShape] = []
    private var undoStack: [[AnnotationShape]] = []
    private var redoStack: [[AnnotationShape]] = []
    private let maxUndoDepth = 60

    var tool: AnnotationTool? = .rect {
        didSet {
            draft = nil
            needsDisplay = true
            onChange?()
        }
    }
    var color: NSColor = .systemRed {
        didSet {
            if textEditor == nil, let index = selectedShapeIndex {
                pushUndo()
                shapes[index].color = color
            }
            if let editor = textEditor {
                editor.textColor = color
                editor.insertionPointColor = color
            }
            needsDisplay = true
        }
    }
    var lineWidth: CGFloat = 4 {
        didSet {
            if textEditor == nil, let index = selectedShapeIndex, shapes[index].tool != .text {
                shapes[index].lineWidth = lineWidth
            }
            needsDisplay = true
        }
    }
    var textSize: CGFloat = 32 {
        didSet {
            if let editor = textEditor {
                applyFont(size: textSize * scale, to: editor)
                growText()
            } else if let index = selectedShapeIndex, shapes[index].tool == .text {
                shapes[index].fontSize = textSize
            }
            needsDisplay = true
        }
    }

    var onChange: (() -> Void)?
    var onToolChange: ((AnnotationTool?) -> Void)?

    var canUndo: Bool { draft != nil || !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isEditingText: Bool { textEditor != nil }

    private var draft: AnnotationShape?
    private var selectedShapeID: UUID?
    private var suppressedShapeID: UUID?
    private var editingShapeID: UUID?
    private var movingShapeID: UUID?
    private var movingLastPixels: CGPoint = .zero

    private var textEditor: NSTextView?
    private var textAnchorPixels: CGPoint = .zero
    private var textWrapPixels: CGFloat = 600

    private var mosaicImage: CGImage?
    private var blurredImage: CGImage?

    private var imagePixelSize: CGSize {
        CGSize(width: image.width, height: image.height)
    }

    private var selectedShapeIndex: Int? {
        guard let id = selectedShapeID else { return nil }
        return shapes.firstIndex { $0.id == id }
    }

    init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
        super.init(frame: NSRect(x: 0, y: 0,
                                 width: (CGFloat(image.width) * scale).rounded(),
                                 height: (CGFloat(image.height) * scale).rounded()))
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: (CGFloat(image.width) * scale).rounded(),
               height: (CGFloat(image.height) * scale).rounded())
    }

    func addShapes(_ new: [AnnotationShape]) {
        pushUndo()
        shapes.append(contentsOf: new)
        needsDisplay = true
        onChange?()
    }

    // MARK: - Editing & Undo/Redo

    private func pushUndo() {
        undoStack.append(shapes)
        if undoStack.count > maxUndoDepth {
            undoStack.removeFirst(undoStack.count - maxUndoDepth)
        }
        redoStack.removeAll()
    }

    func undo() {
        if draft != nil {
            draft = nil
            needsDisplay = true
            onChange?()
            return
        }
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(shapes)
        shapes = previous
        if let id = selectedShapeID, !shapes.contains(where: { $0.id == id }) {
            selectedShapeID = nil
        }
        needsDisplay = true
        onChange?()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(shapes)
        shapes = next
        if let id = selectedShapeID, !shapes.contains(where: { $0.id == id }) {
            selectedShapeID = nil
        }
        needsDisplay = true
        onChange?()
    }

    func deleteSelected() {
        guard let index = selectedShapeIndex else { return }
        pushUndo()
        shapes.remove(at: index)
        selectedShapeID = nil
        needsDisplay = true
        onChange?()
    }

    func adjustSize(_ direction: CGFloat) {
        if textEditor != nil || tool == .text || (selectedShapeIndex.map { shapes[$0].tool == .text } ?? false) {
            let current = selectedShapeIndex.map { shapes[$0].fontSize } ?? textSize
            textSize = min(160, max(14, current + direction * 6))
        } else {
            let current = selectedShapeIndex.map { shapes[$0].lineWidth } ?? lineWidth
            lineWidth = min(40, max(1, current + direction * 2))
        }
        onChange?()
    }

    func setTool(_ newTool: AnnotationTool?) {
        endTextEditing(commit: true)
        tool = newTool
        onToolChange?(newTool)
    }

    func endTextEditing(commit: Bool) {
        guard let view = textEditor else { return }
        let value = view.string.trimmingCharacters(in: .whitespacesAndNewlines)
        textEditor = nil
        view.removeFromSuperview()
        suppressedShapeID = nil

        if let id = editingShapeID {
            editingShapeID = nil
            if commit, let index = shapes.firstIndex(where: { $0.id == id }) {
                pushUndo()
                if value.isEmpty {
                    shapes.remove(at: index)
                    if selectedShapeID == id { selectedShapeID = nil }
                } else {
                    shapes[index].text = value
                    shapes[index].fontSize = textSize
                    shapes[index].textWidth = textWrapPixels
                    shapes[index].color = color
                    selectedShapeID = id
                }
                onChange?()
            }
        } else if commit, !value.isEmpty {
            pushUndo()
            var shape = AnnotationShape(tool: .text, color: color, lineWidth: lineWidth)
            shape.start = textAnchorPixels
            shape.end = textAnchorPixels
            shape.text = value
            shape.fontSize = textSize
            shape.textWidth = textWrapPixels
            shapes.append(shape)
            selectedShapeID = shape.id
            onChange?()
        }
        needsDisplay = true
        window?.makeFirstResponder(self)
    }

    // MARK: - Mouse

    private func toPixels(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x / scale, y: point.y / scale)
    }

    private func shapeID(at pixelPoint: CGPoint) -> UUID? {
        let tolerance = max(6, 6 / scale)
        for shape in shapes.reversed() {
            let tb = shape.tool == .text ? AnnotationRenderer.textBounds(for: shape, imageSize: imagePixelSize) : nil
            if shape.hitTest(pixelPoint, textBounds: tb, tolerance: tolerance) {
                return shape.id
            }
        }
        return nil
    }

    private func textShapeID(at pixelPoint: CGPoint) -> UUID? {
        let tolerance = max(6, 6 / scale)
        for shape in shapes.reversed() where shape.tool == .text {
            let tb = AnnotationRenderer.textBounds(for: shape, imageSize: imagePixelSize)
            if shape.hitTest(pixelPoint, textBounds: tb, tolerance: tolerance) {
                return shape.id
            }
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        let point = toPixels(local)

        let captionsAreTargets = tool == nil || tool == .text
        if captionsAreTargets, event.clickCount >= 2, let id = textShapeID(at: point) {
            endTextEditing(commit: true)
            selectedShapeID = id
            editExistingText(id: id)
            return
        }
        if captionsAreTargets, let id = textShapeID(at: point) {
            endTextEditing(commit: true)
            selectedShapeID = id
            pushUndo()
            movingShapeID = id
            movingLastPixels = point
            needsDisplay = true
            return
        }
        if tool == nil, let id = shapeID(at: point) {
            endTextEditing(commit: true)
            selectedShapeID = id
            pushUndo()
            movingShapeID = id
            movingLastPixels = point
            needsDisplay = true
            return
        }

        if isEditingText {
            endTextEditing(commit: true)
            return
        }

        guard let activeTool = tool else {
            selectedShapeID = nil
            needsDisplay = true
            return
        }

        if activeTool == .text {
            beginText(at: point)
            return
        }
        if activeTool == .number {
            pushUndo()
            let next = (shapes.filter { $0.tool == .number }.map(\.number).max() ?? 0) + 1
            var shape = AnnotationShape(tool: .number, color: color, lineWidth: max(lineWidth, 2 / scale))
            shape.start = point
            shape.end = point
            shape.number = next
            shapes.append(shape)
            selectedShapeID = shape.id
            needsDisplay = true
            onChange?()
            return
        }

        var shape = AnnotationShape(tool: activeTool, color: color, lineWidth: max(lineWidth, 2 / scale))
        if activeTool == .pen || activeTool == .marker {
            shape.points = [point]
        } else {
            shape.start = point
            shape.end = point
        }
        draft = shape
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = toPixels(convert(event.locationInWindow, from: nil))
        if let id = movingShapeID, let index = shapes.firstIndex(where: { $0.id == id }) {
            let dx = point.x - movingLastPixels.x
            let dy = point.y - movingLastPixels.y
            shapes[index].start.x += dx
            shapes[index].start.y += dy
            shapes[index].end.x += dx
            shapes[index].end.y += dy
            shapes[index].points = shapes[index].points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            movingLastPixels = point
            needsDisplay = true
            return
        }
        guard var shape = draft else { return }
        if shape.tool == .pen || shape.tool == .marker {
            if let last = shape.points.last, hypot(point.x - last.x, point.y - last.y) < 1.2 / scale {
                return
            }
            shape.points.append(point)
        } else {
            shape.end = event.modifierFlags.contains(.shift)
                ? AnnotationShape.constrainedEnd(from: shape.start, to: point, tool: shape.tool)
                : point
        }
        draft = shape
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if movingShapeID != nil {
            movingShapeID = nil
            onChange?()
            needsDisplay = true
            return
        }
        guard let shape = draft else { return }
        draft = nil
        if !shape.isDegenerate {
            pushUndo()
            shapes.append(shape)
            selectedShapeID = shape.id
            onChange?()
        }
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.option), event.scrollingDeltaY != 0 {
            adjustSize(event.scrollingDeltaY > 0 ? 1 : -1)
            return
        }
        super.scrollWheel(with: event)
    }

    // MARK: - Multi-line text editor

    private func editExistingText(id: UUID) {
        guard let shape = shapes.first(where: { $0.id == id }) else { return }
        textSize = shape.fontSize
        editingShapeID = id
        suppressedShapeID = id
        beginText(at: shape.start, text: shape.text, existingWidthPixels: shape.textWidth > 0 ? shape.textWidth : nil)
    }

    private func beginText(at pixelPoint: CGPoint, text: String = "", existingWidthPixels: CGFloat? = nil) {
        endTextEditing(commit: true)

        let viewPoint = CGPoint(x: (pixelPoint.x * scale).rounded(), y: (pixelPoint.y * scale).rounded())
        let viewWidth = existingWidthPixels.map { $0 * scale }
            ?? min(max(120, bounds.width - viewPoint.x - 8), 460)
        textWrapPixels = viewWidth / scale
        let viewFontSize = max(10, textSize * scale)

        let container = NSTextContainer(size: NSSize(width: viewWidth, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        let storage = NSTextStorage()
        storage.addLayoutManager(layout)

        let view = NSTextView(frame: NSRect(x: viewPoint.x, y: viewPoint.y,
                                            width: viewWidth.rounded(.down),
                                            height: ceil(viewFontSize * 1.4)),
                              textContainer: container)
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.font = .systemFont(ofSize: viewFontSize, weight: .semibold)
        view.textColor = color
        view.insertionPointColor = color
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.delegate = self
        view.string = text
        addSubview(view)

        textAnchorPixels = pixelPoint
        textEditor = view
        if editingShapeID == nil { selectedShapeID = nil }
        window?.makeFirstResponder(view)
        growText()
    }

    private func applyFont(size: CGFloat, to editor: NSTextView) {
        let font = NSFont.systemFont(ofSize: max(10, size), weight: .semibold)
        editor.font = font
        let whole = NSRange(location: 0, length: editor.textStorage?.length ?? 0)
        editor.textStorage?.addAttribute(.font, value: font, range: whole)
        editor.typingAttributes = [.font: font, .foregroundColor: color]
    }

    private func growText() {
        guard let view = textEditor, let layout = view.layoutManager,
              let container = view.textContainer else { return }
        layout.ensureLayout(for: container)
        let needed = ceil(max(view.font?.pointSize ?? 20, layout.usedRect(for: container).height))
        guard abs(view.frame.height - needed) > 0.5 else { return }
        view.frame = NSRect(x: view.frame.origin.x.rounded(),
                            y: view.frame.origin.y.rounded(),
                            width: view.frame.width.rounded(.down),
                            height: needed)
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
            endTextEditing(commit: true)
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            textView.insertNewlineIgnoringFieldEditor(nil)
            growText()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            endTextEditing(commit: false)
            return true
        default:
            return false
        }
    }

    // MARK: - Keys

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            if mods.contains(.shift) { redo() } else { undo() }
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            deleteSelected()
            return
        }
        if event.keyCode == 33 { adjustSize(-1); return } // [
        if event.keyCode == 30 { adjustSize(1); return }  // ]
        if mods.subtracting(.shift).isEmpty,
           let typed = event.charactersIgnoringModifiers, typed.count == 1,
           let picked = AnnotationTool.tool(forKey: typed) {
            setTool(picked)
            return
        }
        super.keyDown(with: event)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        if let cg = NSGraphicsContext.current?.cgContext {
            cg.saveGState()
            cg.interpolationQuality = .high
            cg.translateBy(x: 0, y: bounds.height)
            cg.scaleBy(x: 1, y: -1)
            cg.draw(image, in: bounds)
            cg.restoreGState()
        }

        let visible = suppressedShapeID == nil ? shapes : shapes.filter { $0.id != suppressedShapeID }
        let all = draft.map { visible + [$0] } ?? visible
        let needsMosaic = all.contains { $0.tool == .mosaic }
        let needsBlur = all.contains { $0.tool == .blur }
        if needsMosaic, mosaicImage == nil { mosaicImage = AnnotationRenderer.makeMosaic(image) }
        if needsBlur, blurredImage == nil { blurredImage = AnnotationRenderer.makeBlur(image) }

        let space = DrawSpace(scale: scale, flipped: true, height: bounds.height)
        for shape in all {
            AnnotationRenderer.draw(shape, space: space,
                                    mosaic: needsMosaic ? mosaicImage : nil,
                                    blurred: needsBlur ? blurredImage : nil,
                                    imageSize: imagePixelSize,
                                    isPreview: true)
        }

        if let id = selectedShapeID, editingShapeID == nil,
           let shape = shapes.first(where: { $0.id == id }) {
            let raw = shape.tool == .text
                ? AnnotationRenderer.textBounds(for: shape, imageSize: imagePixelSize)
                : shape.rect
            let box = space.rect(raw).insetBy(dx: -5, dy: -4)
            let outline = NSBezierPath(rect: box)
            outline.lineWidth = 1.2
            outline.setLineDash([5, 3], count: 2, phase: 0)
            NSColor.white.withAlphaComponent(0.9).setStroke()
            outline.stroke()
        }
    }
}
