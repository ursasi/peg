import AppKit
import CoreGraphics

/// One snip: freeze every screen, let the user drag a rectangle on any of them,
/// then crop at native resolution and hand the result off.
@MainActor
final class SnipSession {
    static let shared = SnipSession()

    enum Finish {
        case copyAndSave
        case pin
        case ocr
    }

    enum Mode {
        case direct   // ⌥Q: release the mouse, it is already copied and saved
        case markup   // ⌥1: tools appear, ⏎ when done
        case record   // ⌃⌥G: the region becomes a GIF / MP4 recorder
        case scroll   // ⌃⌥L: drag a region and the scroll capture starts
    }

    private(set) var isActive = false
    private(set) var mode: Mode = .markup
    private var isDemo = false
    private var windows: [SelectionWindow] = []
    private var shots: [CGDirectDisplayID: Shot] = [:]
    private var samplers: [CGDirectDisplayID: PixelSampler] = [:]
    private var windowSnapshot: WindowSnapshot?

    /// Selection state is kept for one screen at a time, in that screen's own
    /// top-left-origin points.
    private var activeScreen: NSScreen?
    private var anchor: CGPoint?
    private var current: CGPoint?

    /// The window under the pointer before any selection exists, and the point
    /// where it was clicked (a real drag turns that click into a free rectangle).
    private var hoverScreen: NSScreen?
    private(set) var windowHover: CGRect?
    private var windowClick: CGPoint?
    private var hoverTimer: Timer?
    private var lastPolledMouse: CGPoint?

    /// Marks made on the frozen screen, in screen points.
    private(set) var shapes: [AnnotationShape] = []
    private var draftShape: AnnotationShape?
    private var undoStack: [[AnnotationShape]] = []
    private var redoStack: [[AnnotationShape]] = []
    private let maxUndoDepth = 60

    /// Replay history: older captures on this display, newest first. `-1` is
    /// the live frame the snip started from.
    private var historyEntries: [SessionStore.Entry] = []
    private var historyIndex: Int = -1
    private var liveShot: Shot?
    private var liveSelection: (CGPoint, CGPoint)?

    /// The mark the size/colour controls act on, identified by stable UUID so
    /// insertions or deletions never shift the selection onto the wrong shape.
    private(set) var selectedShapeID: UUID?
    /// While a caption is being re-edited its own mark is drawn by the editor.
    var suppressedShapeID: UUID?
    /// Set while a caption is being typed: the size controls belong to the box
    /// on screen, not to a mark behind it.
    var isEditingCaption = false

    private(set) var tool: AnnotationTool?
    var color: NSColor = .systemRed
    var lineWidth: CGFloat = 4
    var textSize: CGFloat = 26

    var isDrafting: Bool { draftShape != nil }
    var canUndo: Bool { draftShape != nil || !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var selectedShapeIndex: Int? {
        guard let id = selectedShapeID else { return nil }
        return shapes.firstIndex { $0.id == id }
    }

    var visibleShapes: [AnnotationShape] {
        var list = suppressedShapeID == nil
            ? shapes
            : shapes.filter { $0.id != suppressedShapeID }
        if let draftShape { list.append(draftShape) }
        return list
    }

    /// Size label for the action bar, reflecting either the active caption,
    /// the selected shape, or the active tool.
    var activeSizeLabel: String {
        if isEditingCaption || tool == .text {
            return "字号 \(Int(textSize))"
        }
        if let index = selectedShapeIndex {
            let shape = shapes[index]
            if shape.tool == .text { return "字号 \(Int(shape.fontSize))" }
            return "粗细 \(Int(shape.lineWidth))"
        }
        return "粗细 \(Int(lineWidth))"
    }

    // MARK: - Start / stop

    /// The snip hotkey does double duty: while a recording or scroll capture is
    /// running it finishes that instead of starting a new snip.
    func hotKeyPressed(mode: Mode = .markup) {
        DebugLog.log("hotkey mode=\(mode) recording=\(Recorder.shared.isRecording) scroll=\(ScrollSession.shared.isActive) active=\(isActive) perm=\(Permissions.hasScreenRecording)")
        if Recorder.shared.isRecording {
            Recorder.shared.stop()
            return
        }
        if ScrollSession.shared.isActive {
            ScrollSession.shared.finish()
            return
        }
        begin(mode: mode, includeSelf: NSEvent.modifierFlags.contains(.shift))
    }

    func begin(mode: Mode = .markup, includeSelf: Bool = false) {
        guard !isActive else { return }
        guard Permissions.ensure() else { return }
        isActive = true
        self.mode = mode
        let keepSelf = includeSelf || Prefs.captureSelf
        DebugLog.log("snip begin mode=\(mode) self=\(keepSelf)")
        let shelfWasVisible = Shelf.shared.isVisible
        if !keepSelf {
            Shelf.shared.hideNow(animated: false)
        }

        Task { @MainActor in
            if !keepSelf, shelfWasVisible {
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
            // Snapshot visible window frames once right alongside screen capture.
            let snapshot = WindowFinder.snapshot(includeSelf: keepSelf)
            do {
                let shots = try await Capture.allDisplays(includeSelf: keepSelf)
                self.windowSnapshot = snapshot
                present(shots)
            } catch {
                isActive = false
                report(error)
            }
        }
    }

    func beginDemo() {
        guard !isActive else { return }
        isActive = true
        isDemo = true
        mode = .markup
        var shots: [CGDirectDisplayID: Shot] = [:]
        for ref in Displays.all {
            let image = DemoImage.make(size: ref.screen.frame.size, scale: ref.screen.backingScaleFactor)
            shots[ref.displayID] = Shot(displayID: ref.displayID, screen: ref.screen, image: image)
        }
        present(shots)

        guard let screen = Displays.underMouse(), let displayID = Displays.id(of: screen), shots[displayID] != nil else {
            return
        }
        activeScreen = screen
        if ProcessInfo.processInfo.environment["PEG_DEMO_EMPTY"] == "1" {
            anchor = nil
            current = nil
        } else {
            anchor = CGPoint(x: 360, y: 300)
            current = CGPoint(x: 980, y: 760)
        }
        for window in windows {
            window.selectionView.demoCursor = CGPoint(x: 1178, y: 402)
        }

        if ProcessInfo.processInfo.environment["PEG_DEMO_SCROLL"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                MainActor.assumeIsolated { self?.beginScroll() }
            }
        }
        redraw()
    }

    /// Lightweight initial hover poller: catches the window under the cursor
    /// even if the user never moves the mouse after pressing the hotkey, and
    /// skips redraws whenever the pointer has not moved. Stops automatically
    /// once a selection exists.
    private func startHoverPolling() {
        stopHoverPolling()
        lastPolledMouse = nil
        pollPointer()
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollPointer() }
        }
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func stopHoverPolling() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        lastPolledMouse = nil
    }

    private func pollPointer() {
        guard isActive, !isDemo else { return }
        if anchor != nil {
            stopHoverPolling()
            return
        }
        let mouse = NSEvent.mouseLocation
        if let last = lastPolledMouse, abs(last.x - mouse.x) < 0.5, abs(last.y - mouse.y) < 0.5 {
            return
        }
        lastPolledMouse = mouse
        guard let screen = Displays.underMouse(),
              let window = windows.first(where: { $0.frame.contains(mouse) })
        else { return }
        let local = CGPoint(x: mouse.x - screen.frame.minX,
                            y: screen.frame.maxY - mouse.y)
        window.selectionView.followPointer(local)
    }

    private func present(_ shots: [CGDirectDisplayID: Shot]) {
        self.shots = shots
        samplers = shots.reduce(into: [:]) { result, pair in
            result[pair.key] = PixelSampler(pair.value.image)
        }

        for shot in shots.values {
            let window = SelectionWindow(shot: shot, sampler: samplers[shot.displayID], session: self)
            window.setFrame(shot.screen.frame, display: false)
            window.orderFrontRegardless()
            windows.append(window)
            if DebugLog.enabled {
                try? "\(window.windowNumber)".write(toFile: "/tmp/peg-winnum", atomically: true, encoding: .utf8)
            }
        }

        startHoverPolling()

        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        let target = windows.first { $0.frame.contains(mouse) } ?? windows.first
        target?.makeKeyAndOrderFront(nil)
        if let view = target?.selectionView {
            target?.makeFirstResponder(view)
        }
    }

    func cancel() {
        guard isActive else { return }
        dismiss()
    }

    private func dismiss() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        shots.removeAll()
        samplers.removeAll()
        windowSnapshot = nil
        activeScreen = nil
        anchor = nil
        current = nil
        hoverScreen = nil
        windowHover = nil
        windowClick = nil
        shapes.removeAll()
        draftShape = nil
        undoStack.removeAll()
        redoStack.removeAll()
        historyEntries.removeAll()
        historyIndex = -1
        liveShot = nil
        liveSelection = nil
        selectedShapeID = nil
        suppressedShapeID = nil
        isEditingCaption = false
        tool = nil
        mode = .markup
        isDemo = false
        stopHoverPolling()
        isActive = false
        NSCursor.arrow.set()
    }

    // MARK: - Geometry

    func allowsMagnifier(on screen: NSScreen) -> Bool {
        activeScreen == nil || activeScreen === screen
    }

    func setSelection(_ rect: CGRect) {
        anchor = CGPoint(x: rect.minX, y: rect.minY)
        current = CGPoint(x: rect.maxX, y: rect.maxY)
        redraw()
    }

    func selection(on screen: NSScreen) -> CGRect? {
        guard activeScreen === screen, let anchor, let current else { return nil }
        let rect = CGRect(x: min(anchor.x, current.x),
                          y: min(anchor.y, current.y),
                          width: abs(anchor.x - current.x),
                          height: abs(anchor.y - current.y))
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        let clipped = rect.intersection(bounds)
        return clipped.isNull ? nil : clipped
    }

    func selectAll() {
        guard let screen = activeScreen ?? Displays.underMouse() ?? NSScreen.main else { return }
        activeScreen = screen
        anchor = .zero
        current = CGPoint(x: screen.frame.width, y: screen.frame.height)
        hoverScreen = nil
        windowHover = nil
        stopHoverPolling()
        redraw()
    }

    // MARK: - Mouse

    func updateHover(on screen: NSScreen, at point: CGPoint) {
        guard anchor == nil, !isDemo else { return }
        let rect = windowSnapshot?.windowRect(atLocalPoint: point, on: screen)
        if rect != windowHover {
            DebugLog.log("hover \(point.x),\(point.y) -> \(rect.map { "\($0)" } ?? "nil")")
        }
        if hoverScreen !== screen || rect != windowHover {
            hoverScreen = screen
            windowHover = rect
            redraw()
        }
    }

    // MARK: - Undo / Redo & Marks

    private func pushUndo() {
        undoStack.append(shapes)
        if undoStack.count > maxUndoDepth {
            undoStack.removeFirst(undoStack.count - maxUndoDepth)
        }
        redoStack.removeAll()
    }

    func setTool(_ newTool: AnnotationTool?) {
        tool = newTool
        draftShape = nil
        redraw()
    }

    func setColor(_ newColor: NSColor) {
        color = newColor
        if !isEditingCaption, let index = selectedShapeIndex {
            pushUndo()
            shapes[index].color = newColor
        }
        redraw()
    }

    func undo() {
        if draftShape != nil {
            draftShape = nil
            redraw()
            return
        }
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(shapes)
        shapes = previous
        if let id = selectedShapeID, !shapes.contains(where: { $0.id == id }) {
            selectedShapeID = nil
        }
        redraw()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(shapes)
        shapes = next
        if let id = selectedShapeID, !shapes.contains(where: { $0.id == id }) {
            selectedShapeID = nil
        }
        redraw()
    }

    func shape(withID id: UUID) -> AnnotationShape? {
        shapes.first { $0.id == id }
    }

    /// Which mark sits under `point`, newest first, using geometry-accurate hit testing.
    func shapeID(at point: CGPoint, imageSize: CGSize) -> UUID? {
        for shape in shapes.reversed() {
            let tBounds = shape.tool == .text ? AnnotationRenderer.textBounds(for: shape, imageSize: imageSize) : nil
            if shape.hitTest(point, textBounds: tBounds) {
                return shape.id
            }
        }
        return nil
    }

    func textShapeID(at point: CGPoint, imageSize: CGSize) -> UUID? {
        for shape in shapes.reversed() where shape.tool == .text {
            let tBounds = AnnotationRenderer.textBounds(for: shape, imageSize: imageSize)
            if shape.hitTest(point, textBounds: tBounds) {
                return shape.id
            }
        }
        return nil
    }

    func bounds(of id: UUID, imageSize: CGSize) -> CGRect? {
        guard let shape = shapes.first(where: { $0.id == id }) else { return nil }
        return shape.tool == .text
            ? AnnotationRenderer.textBounds(for: shape, imageSize: imageSize)
            : shape.rect
    }

    func textRect(for id: UUID, imageSize: CGSize) -> CGRect? {
        guard let shape = shapes.first(where: { $0.id == id && $0.tool == .text }) else { return nil }
        return AnnotationRenderer.textBounds(for: shape, imageSize: imageSize)
    }

    func select(_ id: UUID?) {
        selectedShapeID = id
        if let index = selectedShapeIndex {
            let shape = shapes[index]
            if shape.tool == .text {
                textSize = shape.fontSize
            } else {
                lineWidth = shape.lineWidth
            }
        }
        redraw()
    }

    func deleteSelected() {
        guard let index = selectedShapeIndex else { return }
        pushUndo()
        shapes.remove(at: index)
        selectedShapeID = nil
        redraw()
    }

    func updateText(id: UUID, with text: String, fontSize: CGFloat, textWidth: CGFloat) {
        guard let index = shapes.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        pushUndo()
        if trimmed.isEmpty {
            shapes.remove(at: index)
            if selectedShapeID == id { selectedShapeID = nil }
        } else {
            shapes[index].text = trimmed
            shapes[index].fontSize = fontSize
            shapes[index].textWidth = textWidth
            shapes[index].color = color
            selectedShapeID = id
        }
        redraw()
    }

    func addNumber(at point: CGPoint) {
        pushUndo()
        let next = (shapes.filter { $0.tool == .number }.map(\.number).max() ?? 0) + 1
        var shape = AnnotationShape(tool: .number, color: color, lineWidth: lineWidth)
        shape.start = point
        shape.end = point
        shape.number = next
        shapes.append(shape)
        selectedShapeID = shape.id
        redraw()
    }

    func beginShape(at point: CGPoint) {
        guard let tool else { return }
        var shape = AnnotationShape(tool: tool, color: color, lineWidth: lineWidth)
        if tool == .pen || tool == .marker {
            shape.points = [point]
        } else {
            shape.start = point
            shape.end = point
        }
        draftShape = shape
        redraw()
    }

    func updateShape(to point: CGPoint, constrained: Bool = false) {
        guard var shape = draftShape else { return }
        if shape.tool == .pen || shape.tool == .marker {
            if let last = shape.points.last, hypot(point.x - last.x, point.y - last.y) < 1.2 {
                return
            }
            shape.points.append(point)
        } else {
            shape.end = constrained
                ? AnnotationShape.constrainedEnd(from: shape.start, to: point, tool: shape.tool)
                : point
        }
        draftShape = shape
        redraw()
    }

    func endShape() {
        guard let shape = draftShape else { return }
        draftShape = nil
        if !shape.isDegenerate {
            pushUndo()
            shapes.append(shape)
            selectedShapeID = shape.id
        }
        DebugLog.log("endShape tool=\(shape.tool) degenerate=\(shape.isDegenerate) count=\(shapes.count) rect=\(shape.rect)")
        redraw()
    }

    func addText(_ text: String, at point: CGPoint, textWidth: CGFloat) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pushUndo()
        var shape = AnnotationShape(tool: .text, color: color, lineWidth: lineWidth)
        shape.start = point
        shape.end = point
        shape.text = trimmed
        shape.fontSize = textSize
        shape.textWidth = textWidth
        shapes.append(shape)
        selectedShapeID = shape.id
        redraw()
    }

    func beginMoveShape() {
        pushUndo()
    }

    func moveShape(id: UUID, by delta: CGSize) {
        guard let index = shapes.firstIndex(where: { $0.id == id }) else { return }
        shapes[index].start.x += delta.width
        shapes[index].start.y += delta.height
        shapes[index].end.x += delta.width
        shapes[index].end.y += delta.height
        shapes[index].points = shapes[index].points.map {
            CGPoint(x: $0.x + delta.width, y: $0.y + delta.height)
        }
        redraw()
    }

    /// Nudges the selected shape (or the selection frame) with arrow keys.
    func nudge(dx: CGFloat, dy: CGFloat) {
        if let id = selectedShapeID {
            pushUndo()
            moveShape(id: id, by: CGSize(width: dx, height: dy))
            return
        }
        guard let screen = activeScreen, let rect = selection(on: screen) else { return }
        let limit = CGRect(origin: .zero, size: screen.frame.size)
        let moved = rect.offsetBy(dx: dx, dy: dy)
        let x = min(max(moved.minX, limit.minX), max(limit.minX, limit.maxX - moved.width))
        let y = min(max(moved.minY, limit.minY), max(limit.minY, limit.maxY - moved.height))
        setSelection(CGRect(x: x, y: y, width: moved.width, height: moved.height))
    }

    private func flatten(_ image: CGImage, selection: CGRect, scale: CGFloat) -> CGImage {
        guard !shapes.isEmpty else { return image }
        let marks = shapes.map { $0.transformed(scale: scale, offset: selection.origin) }
        return AnnotationRenderer.flatten(image, shapes: marks) ?? image
    }

    func mouseDown(on screen: NSScreen, at point: CGPoint) {
        DebugLog.log("session.mouseDown \(point) hover=\(windowHover.map { "\($0)" } ?? "nil") anchor=\(String(describing: anchor))")
        if anchor == nil, let rect = windowHover, rect.contains(point) {
            activeScreen = screen
            anchor = CGPoint(x: rect.minX, y: rect.minY)
            current = CGPoint(x: rect.maxX, y: rect.maxY)
            windowClick = point
            hoverScreen = nil
            windowHover = nil
            stopHoverPolling()
            redraw()
            return
        }
        windowClick = nil
        activeScreen = screen
        anchor = point
        current = point
        stopHoverPolling()
        redraw()
    }

    func mouseDragged(on screen: NSScreen, at point: CGPoint) {
        guard activeScreen === screen, anchor != nil else { return }
        if let origin = windowClick {
            guard hypot(point.x - origin.x, point.y - origin.y) > 4 else { return }
            windowClick = nil
            anchor = origin
        }
        current = point
        redraw()
    }

    func mouseUp(on screen: NSScreen, at point: CGPoint) {
        guard activeScreen === screen, anchor != nil else { return }
        let wasWindowClick = windowClick != nil
        if wasWindowClick {
            windowClick = nil
        } else {
            current = point
        }
        redraw()

        if mode == .record, let rect = selection(on: screen), rect.width >= 8, rect.height >= 8 {
            dismiss()
            Task { @MainActor in
                await Recorder.shared.begin(region: rect, on: screen)
            }
            return
        }
        if mode == .scroll, let rect = selection(on: screen), rect.width >= 16, rect.height >= 16 {
            beginScroll()
            return
        }
        if mode == .direct, let rect = selection(on: screen), rect.width >= 8, rect.height >= 8 {
            commit(.copyAndSave)
        }
    }

    // MARK: - Debug input

    func debugEvent(_ kind: String, _ points: [CGPoint]) {
        guard isActive, let firstPoint = points.first,
              let window = windows.first(where: {
                  $0.frame.contains(firstPoint) || $0.frame.contains(points.last ?? firstPoint)
              })
        else { DebugLog.log("debugEvent: no window for \(points)"); return }
        let view = window.selectionView

        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type,
                               location: NSPoint(x: point.x - window.frame.minX,
                                                 y: window.frame.maxY - point.y),
                               modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber,
                               context: nil,
                               eventNumber: 0,
                               clickCount: 1,
                               pressure: 1)
        }

        switch kind {
        case "click":
            if let e = event(.leftMouseDown, firstPoint) { view.mouseDown(with: e) }
            if let e = event(.leftMouseUp, firstPoint) { view.mouseUp(with: e) }
        case "drag":
            guard points.count >= 2, let last = points.last else { return }
            if let e = event(.leftMouseDown, firstPoint) { view.mouseDown(with: e) }
            for point in points.dropFirst() {
                if let e = event(.leftMouseDragged, point) { view.mouseDragged(with: e) }
            }
            if let e = event(.leftMouseUp, last) { view.mouseUp(with: e) }
        case "move":
            view.followPointer(firstPoint)
        default:
            break
        }
    }

    func debugKey(_ code: UInt16) {
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else { return }
        let chars: String = code == 36 ? "\r" : " "
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                           modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           characters: chars, charactersIgnoringModifiers: chars,
                                           isARepeat: false, keyCode: code) else { return }
        DebugLog.log("debugKey \(code) responder=\(String(describing: window.firstResponder))")
        window.sendEvent(event)
    }

    func debugAddText(_ text: String) {
        guard let screen = activeScreen, let rect = selection(on: screen) else { return }
        addText(text, at: CGPoint(x: rect.minX + 20, y: rect.minY + 20), textWidth: 460)
    }

    func debugType(_ text: String) {
        if let editor = windows.compactMap({ $0.selectionView.currentTextEditor }).first {
            editor.insertText(text, replacementRange: editor.selectedRange())
            DebugLog.log("debugType into caption")
            return
        }
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else { return }
        if let editor = window.firstResponder as? NSTextView {
            editor.insertText(text, replacementRange: editor.selectedRange())
        }
    }

    private func redraw() {
        for window in windows {
            window.selectionView.needsDisplay = true
        }
    }

    // MARK: - Keyboard

    private func matches(_ shortcut: Shortcut, _ event: NSEvent) -> Bool {
        guard event.keyCode == UInt16(truncatingIfNeeded: shortcut.keyCode) else { return false }
        var flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if shortcut.modifiers == 0 { flags.remove(.shift) }
        return Shortcut.carbonModifiers(from: flags) == shortcut.modifiers
    }

    func historyStep(older: Bool) {
        if historyEntries.isEmpty { historyEntries = SessionStore.entries() }
        guard let screen = activeScreen ?? Displays.underMouse(),
              let displayID = Displays.id(of: screen) else { return }
        activeScreen = screen
        let matching = historyEntries.filter { $0.meta.displayID == displayID }
        guard !matching.isEmpty else {
            DebugLog.log("history: nothing stored for this display")
            return
        }
        let next = older ? min(historyIndex + 1, matching.count - 1) : max(historyIndex - 1, -1)
        guard next != historyIndex else { return }

        if next < 0 {
            if let live = liveShot { apply(shot: live) }
            historyIndex = -1
            anchor = liveSelection?.0
            current = liveSelection?.1
            liveSelection = nil
            shapes = []
            undoStack.removeAll()
            redoStack.removeAll()
            selectedShapeID = nil
            redraw()
            DebugLog.log("history: back to the live frame")
            return
        }
        guard let (image, meta) = SessionStore.load(matching[next]) else { return }
        if liveShot == nil {
            liveShot = shots[displayID]
            liveSelection = anchor.flatMap { start in current.map { (start, $0) } }
        }
        apply(shot: Shot(displayID: displayID, screen: screen, image: image))
        historyIndex = next
        let box = meta.selection
        if box.count == 4 {
            anchor = CGPoint(x: box[0], y: box[1])
            current = CGPoint(x: box[0] + box[2], y: box[1] + box[3])
        }
        shapes = meta.shapes.map(SessionStore.shape(from:))
        undoStack.removeAll()
        redoStack.removeAll()
        selectedShapeID = nil
        redraw()
        DebugLog.log("history: showing entry \(next) shapes=\(shapes.count)")
    }

    /// Replaces the shot ONLY on the display whose displayID matches.
    private func apply(shot: Shot) {
        shots[shot.displayID] = shot
        let sampler = PixelSampler(shot.image)
        samplers[shot.displayID] = sampler
        for window in windows where window.selectionView.shot.displayID == shot.displayID {
            window.replaceShot(shot, sampler: sampler)
        }
    }

    func keyDown(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        if matches(ShortcutStore.shortcut(for: .historyPrevious), event) {
            historyStep(older: true)
            return true
        }
        if matches(ShortcutStore.shortcut(for: .historyNext), event) {
            historyStep(older: false)
            return true
        }
        if mods.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z":
                if mode == .markup {
                    if mods.contains(.shift) { redo() } else { undo() }
                    return true
                }
            case "c":
                commit(.copyAndSave)
                return true
            case "a":
                selectAll()
                return true
            default:
                break
            }
        }

        // Arrow keys nudge the selected shape or the selection box.
        let step: CGFloat = mods.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: nudge(dx: -step, dy: 0); return true
        case 124: nudge(dx: step, dy: 0); return true
        case 125: nudge(dx: 0, dy: step); return true
        case 126: nudge(dx: 0, dy: -step); return true
        default: break
        }

        // Plain single-key tool shortcuts (when no Cmd/Ctrl/Option is held).
        if mode == .markup, mods.subtracting(.shift).isEmpty,
           let typed = event.charactersIgnoringModifiers, typed.count == 1,
           let tool = AnnotationTool.tool(forKey: typed) {
            setTool(tool)
            return true
        }

        switch event.keyCode {
        case 53: // Esc: leave tool -> clear selected shape -> cancel snip
            if tool != nil {
                setTool(nil)
            } else if selectedShapeID != nil {
                select(nil)
            } else {
                cancel()
            }
            return true
        case 36, 76: // Return, Enter
            commit(.copyAndSave)
            return true
        case 49: // Space: first tool
            if mode == .markup { setTool(.rect) }
            return true
        case 35: // P: pin
            if mods.subtracting(.shift).isEmpty {
                commit(.pin)
                return true
            }
            return false
        case 14: // E: extract text (OCR)
            if mods.subtracting(.shift).isEmpty {
                commit(.ocr)
                return true
            }
            return false
        case 37: // L: scroll capture
            if mods.subtracting(.shift).isEmpty {
                beginScroll()
                return true
            }
            return false
        case 33: // [
            adjustSize(-1)
            return true
        case 30: // ]
            adjustSize(1)
            return true
        default:
            return false
        }
    }

    func adjustSize(_ direction: CGFloat) {
        if isEditingCaption {
            textSize = min(96, max(12, textSize + direction * 4))
            redraw()
            return
        }
        if let index = selectedShapeIndex {
            if shapes[index].tool == .text {
                let updated = min(96, max(12, shapes[index].fontSize + direction * 4))
                shapes[index].fontSize = updated
                textSize = updated
            } else {
                let updated = min(24, max(1, shapes[index].lineWidth + direction))
                shapes[index].lineWidth = updated
                lineWidth = updated
            }
            redraw()
            return
        }
        if tool == .text {
            textSize = min(96, max(12, textSize + direction * 4))
        } else {
            lineWidth = min(24, max(1, lineWidth + direction))
        }
        redraw()
    }

    // MARK: - Commit

    func commit(_ finish: Finish) {
        for window in windows {
            window.selectionView.commitPendingText()
        }
        guard let cropped = cropSelection() else { return }
        DebugLog.log("commit \(finish) rect=\(cropped.onScreen) local=\(cropped.localRect) shapes=\(shapes.count)")

        if finish == .ocr {
            let rawCrop = cropped.image
            let screen = cropped.screen
            dismiss()
            Task { @MainActor in
                do {
                    let text = try await TextOCR.recognize(rawCrop)
                    Clip.copy(text)
                    HUDToast.shared.show("已识别并复制 \(text.count) 字", on: screen)
                } catch {
                    HUDToast.shared.show("未识别到文字", on: screen)
                }
            }
            return
        }

        let onScreen = cropped.onScreen
        let flattened = flatten(cropped.image,
                                selection: cropped.localRect,
                                scale: CGFloat(cropped.image.width) / max(1, cropped.localRect.width))
        let finished = Rounded.apply(flattened)

        // Save replay session asynchronously so dismissing the overlay is instant.
        if let screen = activeScreen, let displayID = Displays.id(of: screen),
           let shot = shots[displayID], let rect = selection(on: screen) {
            SessionStore.saveAsync(frame: shot.image, displayID: displayID,
                                   selection: rect, shapes: shapes)
        }
        dismiss()

        switch finish {
        case .copyAndSave:
            let autoCopy = Prefs.autoCopy
            let needsPNG = autoCopy || Prefs.format == .png
            DispatchQueue.global(qos: .userInitiated).async {
                let pngData = needsPNG ? Clip.pngData(from: finished) : nil
                if autoCopy, let pngData {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { Clip.copy(pngData: pngData) }
                    }
                }
                let savedURL = Storage.save(finished, preEncodedPNG: pngData)
                let thumb = savedURL.flatMap { Thumbnailer.make(from: finished, maxPixel: 560, cacheFor: $0) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let url = savedURL {
                            Shelf.shared.insert(url, thumb: thumb)
                        }
                        Shelf.shared.flash()
                    }
                }
            }
        case .pin:
            PinController.shared.pin(finished, at: onScreen)
        case .ocr:
            break
        }
    }

    private func cropSelection() -> (image: CGImage, screen: NSScreen, onScreen: CGRect, localRect: CGRect)? {
        guard let screen = activeScreen,
              let rect = selection(on: screen),
              rect.width >= 3, rect.height >= 3,
              let displayID = Displays.id(of: screen),
              let shot = shots[displayID]
        else { return nil }

        let scale = shot.scale
        var pixelRect = CGRect(x: rect.minX * scale,
                               y: rect.minY * scale,
                               width: rect.width * scale,
                               height: rect.height * scale).integral
        pixelRect = pixelRect.intersection(CGRect(x: 0, y: 0,
                                                  width: CGFloat(shot.image.width),
                                                  height: CGFloat(shot.image.height)))
        guard pixelRect.width >= 1, pixelRect.height >= 1,
              let cropped = shot.image.cropping(to: pixelRect)
        else { return nil }

        return (cropped, screen, Displays.appKitRect(fromLocalTopLeft: rect, on: screen), rect)
    }

    func beginScrollFromBar() {
        beginScroll()
    }

    private func beginScroll() {
        guard let screen = activeScreen,
              let rect = selection(on: screen),
              rect.width >= 16, rect.height >= 16,
              let displayID = Displays.id(of: screen),
              shots[displayID] != nil
        else { return }
        dismiss()
        ScrollSession.shared.start(region: rect, screen: screen)
    }

    private func report(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "截图失败"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

/// GPU-backed frozen display layer: uploaded once and never redrawn on CPU.
private final class FrozenBackdropView: NSView {
    init(frame: NSRect, image: CGImage) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .nearest
        layer?.contents = image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func setImage(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        CATransaction.commit()
    }
}

/// A borderless window that hosts the GPU-backed frozen screen underneath the
/// transparent vector selection overlay.
final class SelectionWindow: NSWindow {
    private let backdrop: FrozenBackdropView
    let selectionView: SelectionView

    init(shot: Shot, sampler: PixelSampler?, session: SnipSession) {
        let localBounds = NSRect(origin: .zero, size: shot.screen.frame.size)
        backdrop = FrozenBackdropView(frame: localBounds, image: shot.image)
        selectionView = SelectionView(shot: shot, sampler: sampler)
        selectionView.session = session

        super.init(contentRect: shot.screen.frame,
                   styleMask: [.borderless],
                   backing: .buffered,
                   defer: false)
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = false
        isReleasedWhenClosed = false

        let host = NSView(frame: localBounds)
        backdrop.autoresizingMask = [.width, .height]
        selectionView.autoresizingMask = [.width, .height]
        host.addSubview(backdrop)
        host.addSubview(selectionView)
        contentView = host
    }

    func replaceShot(_ newShot: Shot, sampler: PixelSampler?) {
        backdrop.setImage(newShot.image)
        selectionView.replaceShot(newShot, sampler: sampler)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
