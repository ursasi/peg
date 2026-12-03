import AppKit
import ImageIO

struct ShotItem: Identifiable, Equatable {
    let url: URL
    let created: Date
    let thumb: NSImage

    var id: URL { url }

    static func == (a: ShotItem, b: ShotItem) -> Bool { a.url == b.url }
}

/// The clothesline: recent captures hang at the top of the screen, out of the
/// way until the pointer reaches the top edge.
@MainActor
final class Shelf {
    static let shared = Shelf()

    private(set) var items: [ShotItem] = []

    private var panel: NSPanel?
    private var isShown = false
    var isVisible: Bool { isShown }
    var isContextMenuOpen = false
    var isDragging = false

    private var hideWork: DispatchWorkItem?
    private var revealWork: DispatchWorkItem?
    private var slideTimer: Timer?
    private var slideGeneration = 0

    /// Event-driven global/local mouse move monitors (zero CPU wakeups when idle,
    /// and mouseMoved does NOT require Accessibility permission on macOS).
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var lastMouseCheck: CFAbsoluteTime = 0
    /// Lightweight guard timer active ONLY while the shelf is visible on screen.
    private var visibleGuardTimer: Timer?

    private var currentScreen: NSScreen?
    private var content: ShelfContentView?

    private var height: CGFloat { ShelfContentView.height }
    private let limit = 24

    static var lineSize: LineSize {
        get { ShelfMetrics.lineSize }
        set { ShelfMetrics.lineSize = newValue }
    }

    func setSize(_ size: LineSize) {
        ShelfMetrics.lineSize = size
        content?.setItems(items)
        if isShown, let screen = currentScreen {
            reveal(on: screen)
        }
    }

    // MARK: - Lifetime

    func start() {
        HistoryStore.purge()
        reload()
        startPointerMonitoring()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideNow(animated: false) }
        }
    }

    private func startPointerMonitoring() {
        guard globalMouseMonitor == nil else { return }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.throttledPointerMoved() }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.throttledPointerMoved() }
            return event
        }
    }

    private func throttledPointerMoved() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastMouseCheck >= 0.035 else { return }
        lastMouseCheck = now
        pointerMoved()
    }

    private func startVisibleGuard() {
        stopVisibleGuard()
        let timer = Timer(timeInterval: 0.18, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        timer.tolerance = 0.06
        RunLoop.main.add(timer, forMode: .common)
        visibleGuardTimer = timer
    }

    private func stopVisibleGuard() {
        visibleGuardTimer?.invalidate()
        visibleGuardTimer = nil
    }

    // MARK: - Content

    func reload() {
        let folder = Storage.folder
        let limit = self.limit
        Task.detached(priority: .userInitiated) { [weak self] in
            let items = Shelf.scan(folder: folder, limit: limit)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.items = items
                self.content?.setItems(items)
            }
        }
    }

    nonisolated private static func scan(folder: URL, limit: Int) -> [ShotItem] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles])) ?? []

        let recent = urls
            .filter { HistoryStore.extensions.contains($0.pathExtension.lowercased()) }
            .compactMap { url -> (URL, Date)? in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
                let date = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
                return (url, date)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)

        return recent.compactMap { url, date in
            guard let thumb = Thumbnailer.make(url) else { return nil }
            return ShotItem(url: url, created: date, thumb: thumb)
        }
    }

    func setDemoItems(_ demo: [ShotItem]) {
        items = demo
        content?.setItems(items)
    }

    /// Inserts a fresh capture at the front. When `thumb` is provided (already
    /// generated in-memory), no disk decode is needed and only the single new
    /// card is added to the strip instead of rebuilding all 24 cards.
    func insert(_ url: URL, thumb: NSImage? = nil) {
        PinController.shared.resetHistoryCursor()
        if let existing = items.firstIndex(where: { $0.url == url }) {
            if existing > 0 {
                let item = items.remove(at: existing)
                items.insert(item, at: 0)
                content?.setItems(items)
            }
            return
        }
        if let thumb {
            let item = ShotItem(url: url, created: Date(), thumb: thumb)
            commitInsert(item)
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let cg = Thumbnailer.makeCGImage(url) else { return }
            await MainActor.run { [weak self] in
                let decoded = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                self?.commitInsert(ShotItem(url: url, created: Date(), thumb: decoded))
            }
        }
    }

    private func commitInsert(_ item: ShotItem) {
        guard !items.contains(where: { $0.url == item.url }) else { return }
        items.insert(item, at: 0)
        var dropped: [URL] = []
        if items.count > limit {
            dropped = items.suffix(items.count - limit).map(\.url)
            items.removeLast(items.count - limit)
        }
        if let content {
            content.insertNewest(item, dropping: dropped)
        }
    }

    private func saveToDesktop(_ item: ShotItem) {
        guard let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first else { return }
        let stem = item.url.deletingPathExtension().lastPathComponent
        let ext = item.url.pathExtension
        var target = desktop.appendingPathComponent(item.url.lastPathComponent)
        var counter = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = desktop.appendingPathComponent("\(stem)-\(counter).\(ext)")
            counter += 1
        }
        do {
            try FileManager.default.copyItem(at: item.url, to: target)
            HUDToast.shared.show("已保存到桌面")
        } catch {
            HUDToast.shared.show("保存到桌面失败")
        }
    }

    func remove(_ item: ShotItem) {
        try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
        remove(url: item.url)
    }

    /// Removes an item from the clothesline without trashing the file (used to
    /// stay in sync when a file is trashed from HistoryWindow).
    func remove(url: URL) {
        guard items.contains(where: { $0.url == url }) else { return }
        items.removeAll { $0.url == url }
        content?.removeItem(url: url)
    }

    private func edit(_ item: ShotItem) {
        guard !GIFFile.isAnimated(item.url), !GIFFile.isVideo(item.url) else {
            NSWorkspace.shared.open(item.url)
            return
        }
        guard let source = CGImageSourceCreateWithURL(item.url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        hideNow(animated: false)
        AnnotationEditor.shared.present(image: image, on: currentScreen ?? Displays.underMouse())
    }

    private func runOCR(_ item: ShotItem) {
        guard !GIFFile.isVideo(item.url) else { return }
        let screen = currentScreen ?? Displays.underMouse()
        guard let source = CGImageSourceCreateWithURL(item.url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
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

    // MARK: - Show / hide

    func debugPreview(_ index: Int) { content?.debugPreview(index) }
    func debugHover(_ index: Int) { content?.debugHover(index) }
    func debugScroll(_ x: CGFloat) { content?.debugScroll(x) }

    func toggle() {
        if isShown { hideNow() } else { reveal() }
    }

    func flash() {
        let wasShown = isShown
        reveal(autoHideAfter: 1.8)
        guard !wasShown else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            MainActor.assumeIsolated { self?.content?.dropInNewest() }
        }
    }

    func reveal(on screen: NSScreen? = nil, autoHideAfter seconds: TimeInterval? = nil) {
        revealWork?.cancel()
        revealWork = nil
        guard let target = screen ?? Displays.underMouse() ?? NSScreen.main else { return }
        currentScreen = target
        hideWork?.cancel()
        hideWork = nil

        let panel = panel ?? makePanel()
        self.panel = panel

        let top = Displays.menuBarBottom(of: target)
        let shown = NSRect(x: target.frame.minX, y: top - height, width: target.frame.width, height: height)

        if isShown {
            if panel.frame != shown { panel.setFrame(shown, display: true) }
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            isShown = true
            slideIn(panel, to: shown, from: shown.offsetBy(dx: 0, dy: 34))
            content?.settleAll()
        }

        content?.startWave()
        startVisibleGuard()
        if let seconds { scheduleHide(after: seconds) }
    }

    private func slideIn(_ panel: NSPanel, to: NSRect, from: NSRect) {
        slideTimer?.invalidate()
        slideGeneration += 1
        let generation = slideGeneration
        let start = CACurrentMediaTime()
        let duration: TimeInterval = 0.30

        panel.alphaValue = 0
        panel.setFrame(from, display: false)
        panel.orderFrontRegardless()

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self, weak panel] timer in
            MainActor.assumeIsolated {
                guard let self, let panel, generation == self.slideGeneration else {
                    timer.invalidate()
                    return
                }
                let t = min(1, (CACurrentMediaTime() - start) / duration)
                let eased = Shelf.settle(CGFloat(t))
                let y = from.minY + (to.minY - from.minY) * eased
                panel.setFrame(NSRect(x: to.minX, y: y, width: to.width, height: to.height), display: true)
                panel.alphaValue = min(1, CGFloat(t / 0.3))
                if t >= 1 {
                    timer.invalidate()
                    self.slideTimer = nil
                    panel.setFrame(to, display: true)
                    panel.alphaValue = 1
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        slideTimer = timer
    }

    private static func settle(_ t: CGFloat) -> CGFloat {
        1 - exp(-5.5 * t) * cos(7 * t)
    }

    func hideNow(animated: Bool = true) {
        hideWork?.cancel()
        hideWork = nil
        revealWork?.cancel()
        revealWork = nil
        stopVisibleGuard()
        PreviewPanel.shared.hide()
        content?.stopWave()
        content?.clearSelection()
        guard let panel, isShown else { return }
        isShown = false

        guard animated else {
            slideTimer?.invalidate()
            slideTimer = nil
            slideGeneration += 1
            panel.alphaValue = 0
            finishHide(panel)
            return
        }

        slideTimer?.invalidate()
        slideGeneration += 1
        let generation = slideGeneration
        let from = panel.frame
        var to = from
        to.origin.y += 28
        let start = CACurrentMediaTime()
        let duration: TimeInterval = 0.18

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self, weak panel] timer in
            MainActor.assumeIsolated {
                guard let self, let panel, generation == self.slideGeneration else {
                    timer.invalidate()
                    return
                }
                let t = min(1, (CACurrentMediaTime() - start) / duration)
                let eased = CGFloat(t * t)
                panel.setFrame(NSRect(x: to.minX,
                                      y: from.minY + (to.minY - from.minY) * eased,
                                      width: to.width,
                                      height: to.height),
                               display: true)
                panel.alphaValue = 1 - CGFloat(t)
                if t >= 1 {
                    timer.invalidate()
                    self.slideTimer = nil
                    self.finishHide(panel)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        slideTimer = timer
    }

    private func finishHide(_ panel: NSPanel) {
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    private func scheduleHide(after seconds: TimeInterval) {
        guard hideWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isContextMenuOpen, !self.isDragging else {
                    self?.hideWork = nil
                    return
                }
                self.hideNow()
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: height),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = false

        let content = ShelfContentView(frame: NSRect(x: 0, y: 0, width: 800, height: height))
        content.autoresizingMask = [.width, .height]
        content.onCopy = { item in Clip.copy(contentsOf: item.url) }
        content.onEdit = { [weak self] item in self?.edit(item) }
        content.onOCR = { [weak self] item in self?.runOCR(item) }
        content.onOpen = { item in NSWorkspace.shared.open(item.url) }
        content.onReveal = { item in Storage.reveal(item.url) }
        content.onSaveToDesktop = { [weak self] item in self?.saveToDesktop(item) }
        content.onTrash = { [weak self] item in self?.remove(item) }
        content.onPin = { item in PinController.shared.pinFile(at: item.url) }
        content.setItems(items)
        self.content = content
        panel.contentView = content
        return panel
    }

    // MARK: - Pointer

    private func pointerMoved() {
        guard SnipSession.shared.isActive == false else { return }
        if isContextMenuOpen || isDragging {
            hideWork?.cancel()
            hideWork = nil
            return
        }

        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: {
            $0.frame.insetBy(dx: 0, dy: -1).contains(point)
        }) else { return }

        if !isShown {
            let atTopEdge = point.y >= screen.frame.maxY - 2
            let barIsDrawn = screen.visibleFrame.maxY < screen.frame.maxY - 1
            let inDrawnBar = barIsDrawn && point.y >= Displays.menuBarBottom(of: screen) - 1
            if atTopEdge || inDrawnBar {
                armReveal(on: screen)
            } else {
                revealWork?.cancel()
                revealWork = nil
            }
            return
        }

        guard let frame = panel?.frame else { return }
        if frame.contains(point) || point.y >= frame.maxY {
            hideWork?.cancel()
            hideWork = nil
            return
        }
        if point.y < frame.minY - 6 || currentScreen !== screen {
            if ShelfMetrics.linger <= 0 {
                hideNow()
            } else {
                scheduleHide(after: ShelfMetrics.linger)
            }
        }
    }

    private func armReveal(on screen: NSScreen) {
        guard revealWork == nil else { return }
        let dwell = ShelfMetrics.dwell
        guard dwell > 0 else {
            reveal(on: screen)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.revealWork = nil
                guard !self.isShown, !SnipSession.shared.isActive else { return }
                // Re-verify the pointer is still on the top edge when dwell expires.
                let p = NSEvent.mouseLocation
                let atTopEdge = p.y >= screen.frame.maxY - 2
                let barIsDrawn = screen.visibleFrame.maxY < screen.frame.maxY - 1
                let inDrawnBar = barIsDrawn && p.y >= Displays.menuBarBottom(of: screen) - 1
                guard screen.frame.insetBy(dx: 0, dy: -1).contains(p), atTopEdge || inDrawnBar else { return }
                self.reveal(on: screen)
            }
        }
        revealWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + dwell, execute: work)
    }
}
