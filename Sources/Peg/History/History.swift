import AppKit
import ImageIO

/// Reading the shots folder, and throwing away the ones nobody wants any more.
enum HistoryStore {
    /// Formats the shelf and history will show: images, GIFs, and MP4 recordings.
    static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "tif", "tiff", "mp4", "mov"]

    static func files(in folder: URL = Prefs.folderURL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles])) ?? []
        return urls
            .filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { modified($0) > modified($1) }
    }

    static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
    }

    @discardableResult
    static func purge(olderThanDays days: Int = Prefs.historyDays) -> Int {
        guard days > 0 else { return 0 }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        var removed = 0
        for url in files() where modified(url) < cutoff {
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
            removed += 1
        }
        return removed
    }

    static func count(in folder: URL = Prefs.folderURL) -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0
    }
}

struct HistoryEntry {
    let url: URL
    let created: Date
    var thumb: NSImage?
}

/// Every shot on disk, in one window. Opens instantaneously and decodes
/// thumbnails asynchronously off the main thread.
@MainActor
final class HistoryWindow: NSWindowController {
    static let shared = HistoryWindow()

    private let scroll = NSScrollView()
    private let grid = HistoryGrid()
    private let search = NSSearchField()
    private let countLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "")
    private var all: [HistoryEntry] = []
    private var thumbTasks: [URL: Task<Void, Never>] = [:]
    private var loadGeneration = 0

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = "截图历史"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 620, height: 420)
        window.center()
        super.init(window: window)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(grid)
    }

    func reloadIfOpen() {
        if window?.isVisible == true { reload() }
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let title = NSTextField(labelWithString: "截图历史")
        title.font = .systemFont(ofSize: 13, weight: .semibold)

        search.placeholderString = "搜索文件名"
        search.font = .systemFont(ofSize: 12)
        search.target = self
        search.action = #selector(searchChanged)
        search.widthAnchor.constraint(equalToConstant: 220).isActive = true

        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right

        let header = NSStackView(views: [title, search, NSView(), countLabel])
        header.orientation = .horizontal
        header.spacing = 12
        header.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(header)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = grid
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)

        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(emptyLabel)

        let hint = NSTextField(labelWithString:
            "单击选中 · 双击标注 · ⌘C 复制 · ⏎ 复制并关闭 · 空格 贴图 · ⌫ 移到废纸篓 · 可直接拖出")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(hint)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            header.heightAnchor.constraint(equalToConstant: 26),

            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),

            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),

            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            hint.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            hint.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),

            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: 0)
        ])

        grid.onCopyAndClose = { [weak self] entry in self?.copy(entry, closeWindow: true) }
        grid.onCopyOnly = { [weak self] entry in self?.copy(entry, closeWindow: false) }
        grid.onEdit = { entry in HistoryWindow.edit(entry) }
        grid.onOCR = { [weak self] entry in self?.runOCR(entry) }
        grid.onPin = { entry in
            guard !GIFFile.isVideo(entry.url) else {
                NSWorkspace.shared.open(entry.url)
                return
            }
            PinController.shared.pinFile(at: entry.url)
        }
        grid.onReveal = { entry in NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
        grid.onTrash = { [weak self] entry in self?.trash(entry) }
    }

    private func reload() {
        cancelThumbTasks()
        loadGeneration += 1
        let gen = loadGeneration

        let urls = HistoryStore.files()
        all = urls.map { HistoryEntry(url: $0, created: HistoryStore.modified($0), thumb: nil) }
        applyFilter(preserveSelection: false)
        loadThumbnails(for: urls, generation: gen)
    }

    private func cancelThumbTasks() {
        thumbTasks.values.forEach { $0.cancel() }
        thumbTasks.removeAll()
    }

    /// Decodes thumbnails asynchronously off the main thread in bounded batches
    /// so opening a folder with hundreds of shots never stalls the UI.
    private func loadThumbnails(for urls: [URL], generation: Int) {
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            for url in urls {
                if Task.isCancelled { return }
                guard let cg = Thumbnailer.makeCGImage(url, maxPixel: 420) else { continue }
                await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == generation else { return }
                    let thumb = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    if let idx = self.all.firstIndex(where: { $0.url == url }) {
                        self.all[idx].thumb = thumb
                    }
                    self.grid.updateThumbnail(for: url, image: thumb)
                }
            }
        }
        if let first = urls.first {
            thumbTasks[first] = task
        }
    }

    private func applyFilter(preserveSelection: Bool) {
        let needle = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = needle.isEmpty ? all : all.filter { $0.url.lastPathComponent.lowercased().contains(needle) }
        grid.setItems(shown, preserveSelection: preserveSelection)
        countLabel.stringValue = "\(shown.count) 张"
        emptyLabel.isHidden = !shown.isEmpty
        emptyLabel.stringValue = all.isEmpty ? "暂无截图" : "没有匹配的截图"
        fitWindow(to: shown.count)
    }

    private func fitWindow(to count: Int) {
        guard let window, let content = window.contentView else { return }
        let usable = max(320, content.bounds.width - 32)
        let columns = max(1, Int((usable + 12) / (158 + 12)))
        let rows = max(1, (count + columns - 1) / columns)
        let gridHeight = 32 + CGFloat(rows) * (124 + 12)
        let chrome: CGFloat = 104
        let target = min(700, max(320, gridHeight + chrome))
        let delta = target - content.bounds.height
        guard abs(delta) > 2 else { return }
        var frame = window.frame
        frame.size.height += delta
        frame.origin.y -= delta
        window.setFrame(frame, display: true, animate: false)
    }

    @objc private func searchChanged() {
        applyFilter(preserveSelection: false)
    }

    private func copy(_ entry: HistoryEntry, closeWindow: Bool) {
        Clip.copy(contentsOf: entry.url)
        if closeWindow {
            window?.close()
        } else {
            HUDToast.shared.show("已复制到剪贴板", on: window?.screen)
        }
    }

    private func trash(_ entry: HistoryEntry) {
        try? FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
        all.removeAll { $0.url == entry.url }
        Shelf.shared.remove(url: entry.url)
        applyFilter(preserveSelection: true)
    }

    private func runOCR(_ entry: HistoryEntry) {
        guard !GIFFile.isVideo(entry.url),
              let source = CGImageSourceCreateWithURL(entry.url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        let screen = window?.screen ?? Displays.underMouse()
        Task { @MainActor in
            do {
                let text = try await TextOCR.recognize(image)
                Clip.copy(text)
                HUDToast.shared.show("已识别并复制 \(text.count) 字", on: screen)
            } catch {
                HUDToast.shared.show("未识别到文字", on: screen)
            }
        }
    }

    private static func edit(_ entry: HistoryEntry) {
        if GIFFile.isAnimated(entry.url) || GIFFile.isVideo(entry.url) {
            NSWorkspace.shared.open(entry.url)
            return
        }
        guard let source = CGImageSourceCreateWithURL(entry.url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        let screen = HistoryWindow.shared.window?.screen ?? Displays.underMouse()
        HistoryWindow.shared.window?.orderOut(nil)
        AnnotationEditor.shared.present(image: image, on: screen)
    }
}

final class HistoryGrid: NSView {
    var onCopyAndClose: ((HistoryEntry) -> Void)?
    var onCopyOnly: ((HistoryEntry) -> Void)?
    var onEdit: ((HistoryEntry) -> Void)?
    var onOCR: ((HistoryEntry) -> Void)?
    var onPin: ((HistoryEntry) -> Void)?
    var onReveal: ((HistoryEntry) -> Void)?
    var onTrash: ((HistoryEntry) -> Void)?

    private var cells: [HistoryCell] = []
    private var cellByURL: [URL: HistoryCell] = [:]
    private var selected = 0

    private let cellSize = NSSize(width: 158, height: 124)
    private let gap: CGFloat = 12
    private let padding: CGFloat = 16

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func setItems(_ items: [HistoryEntry], preserveSelection: Bool) {
        let oldSelected = selected
        cells.forEach { $0.removeFromSuperview() }
        cellByURL.removeAll(keepingCapacity: true)
        cells = items.map { entry in
            let cell = HistoryCell(entry: entry)
            cell.onCopy = { [weak self] in self?.onCopyOnly?(entry) }
            cell.onEdit = { [weak self] in self?.onEdit?(entry) }
            cell.onOCR = { [weak self] in self?.onOCR?(entry) }
            cell.onPin = { [weak self] in self?.onPin?(entry) }
            cell.onReveal = { [weak self] in self?.onReveal?(entry) }
            cell.onTrash = { [weak self] in self?.onTrash?(entry) }
            cell.onSelect = { [weak self] in self?.select(cell) }
            addSubview(cell)
            cellByURL[entry.url] = cell
            return cell
        }
        if preserveSelection && !cells.isEmpty {
            selected = min(oldSelected, cells.count - 1)
        } else {
            selected = 0
        }
        needsLayout = true
        updateSelection()
    }

    func updateThumbnail(for url: URL, image: NSImage) {
        cellByURL[url]?.setThumbnail(image)
    }

    private var availableWidth: CGFloat {
        max(superview?.bounds.width ?? bounds.width, 320)
    }

    override func layout() {
        super.layout()
        let width = availableWidth
        guard !cells.isEmpty else {
            setFrameSize(NSSize(width: width, height: max(120, superview?.bounds.height ?? 120)))
            return
        }
        let columns = max(1, Int((width - padding * 2 + gap) / (cellSize.width + gap)))
        for (index, cell) in cells.enumerated() {
            let column = index % columns
            let row = index / columns
            cell.frame = NSRect(x: padding + CGFloat(column) * (cellSize.width + gap),
                                y: padding + CGFloat(row) * (cellSize.height + gap),
                                width: cellSize.width,
                                height: cellSize.height)
        }
        let rows = (cells.count + columns - 1) / columns
        setFrameSize(NSSize(width: width,
                            height: padding * 2 + CGFloat(rows) * (cellSize.height + gap)))
    }

    private func select(_ cell: HistoryCell) {
        guard let index = cells.firstIndex(where: { $0 === cell }) else { return }
        selected = index
        window?.makeFirstResponder(self)
        updateSelection()
    }

    private func updateSelection() {
        for (index, cell) in cells.enumerated() {
            cell.isSelected = index == selected
        }
    }

    private func step(_ delta: Int) {
        guard !cells.isEmpty else { return }
        let next = min(max(0, selected + delta), cells.count - 1)
        guard next != selected else { return }
        selected = next
        updateSelection()
        scrollToVisible(cells[selected].frame)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            if cells.indices.contains(selected) { onCopyOnly?(cells[selected].entry) }
            return
        }
        switch event.keyCode {
        case 53:
            window?.close()
        case 123: step(-1)
        case 124: step(1)
        case 126: step(-1 * max(1, columnsCount()))
        case 125: step(max(1, columnsCount()))
        case 36, 76:
            if cells.indices.contains(selected) { onCopyAndClose?(cells[selected].entry) }
        case 49:
            if cells.indices.contains(selected) { onPin?(cells[selected].entry) }
        case 51, 117:
            if cells.indices.contains(selected) { onTrash?(cells[selected].entry) }
        default:
            super.keyDown(with: event)
        }
    }

    private func columnsCount() -> Int {
        max(1, Int((availableWidth - padding * 2 + gap) / (cellSize.width + gap)))
    }
}

/// One shot in the history grid: single click selects, double click annotates,
/// drag exports file URL directly to any target app.
final class HistoryCell: NSView, NSDraggingSource {
    let entry: HistoryEntry
    private var thumb: NSImage?
    var isSelected = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }

    var onCopy: (() -> Void)?
    var onEdit: (() -> Void)?
    var onOCR: (() -> Void)?
    var onPin: (() -> Void)?
    var onReveal: (() -> Void)?
    var onTrash: (() -> Void)?
    var onSelect: (() -> Void)?

    init(entry: HistoryEntry) {
        self.entry = entry
        self.thumb = entry.thumb
        super.init(frame: .zero)
        toolTip = entry.url.lastPathComponent
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func setThumbnail(_ image: NSImage) {
        thumb = image
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
        if event.clickCount >= 2 {
            onEdit?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: entry.url as NSURL)
        item.setDraggingFrame(bounds.insetBy(dx: 8, dy: 8), contents: thumb)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    override func rightMouseDown(with event: NSEvent) {
        onSelect?()
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "复制 (⌘C)") { [weak self] in self?.onCopy?() })
        if !GIFFile.isVideo(entry.url) {
            if !GIFFile.isAnimated(entry.url) {
                menu.addItem(ClosureMenuItem(title: "标注…") { [weak self] in self?.onEdit?() })
            }
            menu.addItem(ClosureMenuItem(title: "识别文字 (OCR)") { [weak self] in self?.onOCR?() })
            menu.addItem(ClosureMenuItem(title: "贴到屏幕上") { [weak self] in self?.onPin?() })
        }
        menu.addItem(ClosureMenuItem(title: "在访达中显示") { [weak self] in self?.onReveal?() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "移到废纸篓") { [weak self] in self?.onTrash?() })
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 9, yRadius: 9)
        if isSelected {
            NSColor.systemBlue.withAlphaComponent(0.12).setFill()
        } else if hovering {
            NSColor.quaternaryLabelColor.withAlphaComponent(0.10).setFill()
        } else {
            NSColor.textBackgroundColor.setFill()
        }
        plate.fill()

        if isSelected {
            NSColor.systemBlue.setStroke()
            plate.lineWidth = 2
            plate.stroke()
        } else {
            NSColor.separatorColor.setStroke()
            plate.lineWidth = 1
            plate.stroke()
        }

        let inset: CGFloat = 8
        let labelHeight: CGFloat = 16
        let box = NSRect(x: inset, y: inset,
                         width: bounds.width - inset * 2,
                         height: bounds.height - inset * 2 - labelHeight)

        if let image = thumb {
            let aspect = image.size.width / max(1, image.size.height)
            var rect = box
            if box.width / box.height > aspect {
                rect.size.width = box.height * aspect
                rect.origin.x = box.minX + (box.width - rect.width) / 2
            } else {
                rect.size.height = box.width / aspect
                rect.origin.y = box.minY + (box.height - rect.height) / 2
            }

            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).addClip()
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            NSColor.quaternaryLabelColor.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: 6, dy: 6), xRadius: 5, yRadius: 5).fill()
        }

        if GIFFile.isAnimated(entry.url) || GIFFile.isVideo(entry.url) {
            let tag = (GIFFile.isVideo(entry.url) ? "MP4" : "GIF") as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let s = tag.size(withAttributes: attrs)
            let p = CGRect(x: box.maxX - s.width - 10, y: box.minY + 3, width: s.width + 8, height: s.height + 4)
            NSColor.black.withAlphaComponent(0.62).setFill()
            NSBezierPath(roundedRect: p, xRadius: 3, yRadius: 3).fill()
            tag.draw(at: NSPoint(x: p.minX + 4, y: p.minY + 2), withAttributes: attrs)
        }

        let name = entry.url.lastPathComponent
            .replacingOccurrences(of: "Peg ", with: "")
            .replacingOccurrences(of: ".\(entry.url.pathExtension)", with: "")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let text = NSAttributedString(string: name, attributes: attributes)
        text.draw(in: NSRect(x: inset, y: bounds.maxY - labelHeight - 1,
                             width: bounds.width - inset * 2, height: labelHeight))
    }
}
