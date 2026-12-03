import AppKit

/// Sizes for the line, from the menu bar.
enum LineSize: String, CaseIterable {
    case small, medium, large

    var scale: CGFloat {
        switch self {
        case .small: return 0.8
        case .medium: return 1
        case .large: return 1.35
        }
    }

    var title: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }
}

enum ShelfMetrics {
    static var lineSize: LineSize {
        get { LineSize(rawValue: UserDefaults.standard.string(forKey: "lineSize") ?? "") ?? .medium }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "lineSize") }
    }

    static var scale: CGFloat { lineSize.scale }

    static var dwell: TimeInterval {
        get { UserDefaults.standard.object(forKey: "shelfDwell") as? Double ?? 0.35 }
        set { UserDefaults.standard.set(newValue, forKey: "shelfDwell") }
    }

    static var linger: TimeInterval {
        get { UserDefaults.standard.object(forKey: "shelfLinger") as? Double ?? 0.3 }
        set { UserDefaults.standard.set(newValue, forKey: "shelfLinger") }
    }

    static let dwellChoices: [TimeInterval] = [0, 0.2, 0.35, 0.6, 1]
    static let lingerChoices: [TimeInterval] = [0, 0.3, 0.6, 1.2, 2]

    static let dwellTitles = ["立刻", "0.2 秒", "0.35 秒", "0.6 秒", "1 秒"]
    static let lingerTitles = ["立刻", "0.3 秒", "0.6 秒", "1.2 秒", "2 秒"]

    static var cardMaxHeight: CGFloat { (76 * scale).rounded() }
    static var cardMaxWidth: CGFloat { (210 * scale).rounded() }
    static var pegHeight: CGFloat { (15 * scale).rounded() }
    static var inset: CGFloat { max(3, (5 * scale).rounded()) }
    static var gap: CGFloat { (30 * scale).rounded() }
    static var ropeOffset: CGFloat { (4 * scale).rounded() }
    static var side: CGFloat { (26 * scale).rounded() }
    /// Space below the paper frame for the timestamp capsule.
    static var stampHeight: CGFloat { (18 * scale).rounded() }
    /// Extra padding inside each ThumbView so shadows and the blue selection
    /// ring never clip at the view's edges.
    static let shadowMargin: CGFloat = 10
}

/// The clothesline: a rope that sags under the menu bar with shots pegged to it.
final class ShelfContentView: NSView {
    static let ropeTop: CGFloat = 22
    static var ropeSag: (CGFloat) -> CGFloat = { width in min(30, width * 0.018) }

    static var height: CGFloat {
        ropeTop + 30 + ShelfMetrics.pegHeight + ShelfMetrics.cardMaxHeight
            + ShelfMetrics.inset * 2 + ShelfMetrics.stampHeight + ShelfMetrics.shadowMargin + 12
    }

    static var wavePhase: CGFloat = 0
    static var waveAmplitude: CGFloat { 4 * ShelfMetrics.scale }
    static var waveLength: CGFloat { 240 * ShelfMetrics.scale }

    static func ropeY(x: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0 else { return ropeTop }
        let f = min(1, max(0, x / width))
        let sag = 4 * ropeSag(width) * f * (1 - f)
        let pinned = min(1, min(f, 1 - f) * 40)
        let phase = x / waveLength * 2 * .pi + wavePhase
        return ropeTop + sag + sin(phase) * waveAmplitude * pinned
    }

    static func ropeSlope(x: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let step: CGFloat = 1
        return (ropeY(x: x + step, width: width) - ropeY(x: x - step, width: width)) / (2 * step)
    }

    private let header = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "")
    private let scroll = HorizontalScrollView()
    private let strip = ThumbStrip()
    private var ropeView: RopeView?
    private var waveTimer: Timer?
    private var wavePaused = false

    var onCopy: ((ShotItem) -> Void)?
    var onEdit: ((ShotItem) -> Void)?
    var onOCR: ((ShotItem) -> Void)?
    var onOpen: ((ShotItem) -> Void)?
    var onSaveToDesktop: ((ShotItem) -> Void)?
    var onReveal: ((ShotItem) -> Void)?
    var onTrash: ((ShotItem) -> Void)?
    var onPin: ((ShotItem) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: 1)
        header.attributedStringValue = NSAttributedString(
            string: "PEG",
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .bold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.8),
                .kern: 2.5,
                .shadow: shadow
            ])
        addSubview(header)

        hint.alignment = .right
        addSubview(hint)

        addSubview(emptyLabel)
        refreshHints()

        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.documentView = strip
        scroll.onScroll = { [weak self] in
            guard let self else { return }
            self.previewClosed()
            self.strip.updateWavePositions()
        }
        addSubview(scroll)

        let rope = RopeView(frame: bounds)
        rope.autoresizingMask = [.width, .height]
        addSubview(rope, positioned: .below, relativeTo: scroll)
        ropeView = rope

        strip.host = self
        strip.onCopy = { [weak self] item in self?.onCopy?(item) }
        strip.onEdit = { [weak self] item in self?.onEdit?(item) }
        strip.onOCR = { [weak self] item in self?.onOCR?(item) }
        strip.onOpen = { [weak self] item in self?.onOpen?(item) }
        strip.onSaveToDesktop = { [weak self] item in self?.onSaveToDesktop?(item) }
        strip.onReveal = { [weak self] item in self?.onReveal?(item) }
        strip.onTrash = { [weak self] item in self?.onTrash?(item) }
        strip.onPin = { [weak self] item in self?.onPin?(item) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func dropInNewest() { strip.dropInNewest() }
    func settleAll() { strip.enterAll() }
    func clearSelection() { strip.clearSelection() }

    func setItems(_ items: [ShotItem]) {
        strip.setItems(items)
        emptyLabel.isHidden = !items.isEmpty
        scroll.isHidden = items.isEmpty
        needsLayout = true
        needsDisplay = true
        DispatchQueue.main.async { [weak self] in self?.scrollToNewest() }
    }

    func insertNewest(_ item: ShotItem, dropping dropped: [URL]) {
        strip.insertNewest(item, dropping: dropped)
        let isEmpty = strip.isEmpty
        emptyLabel.isHidden = !isEmpty
        scroll.isHidden = isEmpty
        needsLayout = true
        needsDisplay = true
        DispatchQueue.main.async { [weak self] in self?.scrollToNewest() }
    }

    func removeItem(url: URL) {
        strip.removeItem(url: url)
        let isEmpty = strip.isEmpty
        emptyLabel.isHidden = !isEmpty
        scroll.isHidden = isEmpty
        needsLayout = true
        needsDisplay = true
    }

    /// The rope only ripples while the line is on screen. Cards update via
    /// GPU `CALayer` transforms (zero bitmap redraws per frame).
    func startWave() {
        refreshHints()
        guard waveTimer == nil else { return }
        wavePaused = false
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.wavePaused else { return }
                ShelfContentView.wavePhase += 0.08
                self.ropeView?.needsDisplay = true
                self.strip.updateWavePositions()
            }
        }
        timer.tolerance = 0.015
        RunLoop.main.add(timer, forMode: .common)
        waveTimer = timer
    }

    func stopWave() {
        waveTimer?.invalidate()
        waveTimer = nil
    }

    func pauseWave(_ paused: Bool) {
        wavePaused = paused
    }

    private func scrollToNewest() {
        guard !scroll.isHidden else { return }
        let clip = scroll.contentView
        let maxX = max(0, strip.frame.width - clip.bounds.width)
        guard maxX > 0 else { return }
        clip.scroll(to: NSPoint(x: maxX, y: 0))
        scroll.reflectScrolledClipView(clip)
        strip.updateWavePositions()
    }

    private func previewClosed() {
        strip.closePreviews()
    }

    func debugPreview(_ index: Int) { strip.debugPreview(index) }
    func debugHover(_ index: Int) { strip.debugHover(index) }

    func debugScroll(_ x: CGFloat) {
        let clip = scroll.contentView
        let maxX = max(0, strip.frame.width - clip.bounds.width)
        clip.scroll(to: NSPoint(x: min(max(0, x), maxX), y: 0))
        scroll.reflectScrolledClipView(clip)
        scroll.onScroll?()
    }

    override func layout() {
        super.layout()
        let side: CGFloat = ShelfMetrics.side
        header.sizeToFit()
        header.frame.origin = NSPoint(x: side, y: 4)
        hint.sizeToFit()
        hint.frame.origin = NSPoint(x: bounds.width - hint.frame.width - side, y: 5)
        needsDisplay = true
        emptyLabel.sizeToFit()
        emptyLabel.frame.origin = NSPoint(
            x: bounds.midX - emptyLabel.frame.width / 2,
            y: Self.ropeY(x: bounds.midX, width: bounds.width) + 34)

        scroll.frame = bounds
        strip.setFrameSize(NSSize(width: max(strip.intrinsicContentSize.width, bounds.width),
                                  height: bounds.height))
        strip.needsLayout = true
    }

    func refreshHints() {
        let snip = ShortcutStore.shortcut(for: .snip).display
        let line = ShortcutStore.shortcut(for: .shelf).display
        hint.attributedStringValue = Self.text("\(snip) 截图　·　点图复制　·　⌘点多选　·　悬浮预览　·　拖出去用　·　\(line) 收起",
                                               size: 11, alpha: 0.95)
        emptyLabel.attributedStringValue = Self.text("按 \(snip) 截一张，它就挂在这根线上",
                                                     size: 12, alpha: 0.8)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !hint.isHidden, hint.frame.width > 0 else { return }
        let pill = hint.frame.insetBy(dx: -9, dy: -4)
        NSColor(calibratedWhite: 0.06, alpha: 0.72).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
    }

    private static func text(_ string: String, size: CGFloat, alpha: CGFloat) -> NSAttributedString {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: 1)
        return NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: size),
            .foregroundColor: NSColor.white.withAlphaComponent(alpha),
            .shadow: shadow
        ])
    }
}

/// The rope itself, drawn behind the cards.
final class RopeView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width
        guard width > 0 else { return }

        let startX: CGFloat = -24
        let endX = width + 24
        let steps = 140
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: NSPoint(x: startX, y: ShelfContentView.ropeY(x: startX, width: width)))
        for step in 1...steps {
            let x = startX + (endX - startX) * CGFloat(step) / CGFloat(steps)
            path.line(to: NSPoint(x: x, y: ShelfContentView.ropeY(x: x, width: width)))
        }

        path.lineWidth = 3.0
        NSColor.black.withAlphaComponent(0.34).setStroke()
        path.stroke()

        path.lineWidth = 2.0
        NSColor(white: 0.58, alpha: 0.95).setStroke()
        path.stroke()

        if let highlight = path.copy() as? NSBezierPath {
            highlight.transform(using: AffineTransform(translationByX: 0, byY: -0.7))
            highlight.lineWidth = 0.6
            NSColor.white.withAlphaComponent(0.55).setStroke()
            highlight.stroke()
        }
    }
}

final class HorizontalScrollView: NSScrollView {
    var onScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onScroll?()
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            let clip = contentView
            let maxX = max(0, (documentView?.frame.width ?? 0) - clip.bounds.width)
            var origin = clip.bounds.origin
            origin.x = min(max(0, origin.x - event.scrollingDeltaY), maxX)
            clip.scroll(to: origin)
            reflectScrolledClipView(clip)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

final class ThumbStrip: NSView {
    weak var host: NSView?
    private var thumbs: [ThumbView] = []
    private(set) var selection: Set<URL> = []
    private weak var hovered: ThumbView?
    private var previewWork: DispatchWorkItem?

    var isEmpty: Bool { thumbs.isEmpty }

    var onCopy: ((ShotItem) -> Void)?
    var onEdit: ((ShotItem) -> Void)?
    var onOCR: ((ShotItem) -> Void)?
    var onOpen: ((ShotItem) -> Void)?
    var onSaveToDesktop: ((ShotItem) -> Void)?
    var onReveal: ((ShotItem) -> Void)?
    var onTrash: ((ShotItem) -> Void)?
    var onPin: ((ShotItem) -> Void)?

    override var isFlipped: Bool { true }

    private func makeThumb(for item: ShotItem) -> ThumbView {
        let view = ThumbView(item: item)
        view.isSelected = selection.contains(item.url)
        view.onCopy = { [weak self] in self?.onCopy?(item) }
        view.onEdit = { [weak self] in self?.onEdit?(item) }
        view.onOCR = { [weak self] in self?.onOCR?(item) }
        view.onOpen = { [weak self] in self?.onOpen?(item) }
        view.onSaveToDesktop = { [weak self] in self?.onSaveToDesktop?(item) }
        view.onReveal = { [weak self] in self?.onReveal?(item) }
        view.onTrash = { [weak self] in self?.onTrash?(item) }
        view.onPin = { [weak self] in self?.onPin?(item) }
        view.strip = self
        return view
    }

    func setItems(_ items: [ShotItem]) {
        let previous = Set(thumbs.map { $0.item.url })
        thumbs.forEach { $0.removeFromSuperview() }
        selection.formIntersection(Set(items.map(\.url)))

        thumbs = items.reversed().map { item in
            let view = makeThumb(for: item)
            addSubview(view)
            if !previous.isEmpty, !previous.contains(item.url), host?.window?.isVisible == true {
                view.dropIn()
            }
            return view
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// Incrementally appends one new card at the right end of the rope without
    /// rebuilding or invalidating caches on any existing cards.
    func insertNewest(_ item: ShotItem, dropping dropped: [URL]) {
        if !dropped.isEmpty {
            let droppedSet = Set(dropped)
            thumbs.removeAll { thumb in
                if droppedSet.contains(thumb.item.url) {
                    thumb.removeFromSuperview()
                    selection.remove(thumb.item.url)
                    return true
                }
                return false
            }
        }
        let view = makeThumb(for: item)
        addSubview(view)
        thumbs.append(view)
        invalidateIntrinsicContentSize()
        needsLayout = true
        if host?.window?.isVisible == true {
            DispatchQueue.main.async { [weak view] in view?.dropIn() }
        }
    }

    func removeItem(url: URL) {
        selection.remove(url)
        thumbs.removeAll { thumb in
            if thumb.item.url == url {
                if hovered === thumb { pointer(on: nil) }
                thumb.removeFromSuperview()
                return true
            }
            return false
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    func debugPreview(_ index: Int) {
        guard index >= 0, index < thumbs.count else { return }
        thumbs[index].debugPreview()
    }

    func closePreviews() {
        previewWork?.cancel()
        previewWork = nil
        hovered = nil
        PreviewPanel.shared.hide()
    }

    func pointer(on thumb: ThumbView?) {
        guard hovered !== thumb else { return }
        hovered = thumb
        previewWork?.cancel()
        previewWork = nil
        (host as? ShelfContentView)?.pauseWave(thumb != nil)
        guard let thumb else {
            PreviewPanel.shared.hide(after: 0.14)
            return
        }
        PreviewPanel.shared.cancelHide()
        let work = DispatchWorkItem { [weak self, weak thumb] in
            MainActor.assumeIsolated {
                guard let self, let thumb, self.hovered === thumb else { return }
                thumb.showPreviewNow()
            }
        }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20, execute: work)
    }

    // MARK: - Selection

    func toggleSelection(_ thumb: ThumbView) {
        if selection.contains(thumb.item.url) {
            selection.remove(thumb.item.url)
        } else {
            selection.insert(thumb.item.url)
        }
        thumb.isSelected = selection.contains(thumb.item.url)
    }

    func clearSelection() {
        guard !selection.isEmpty else { return }
        selection.removeAll()
        for thumb in thumbs { thumb.isSelected = false }
    }

    override func mouseDown(with event: NSEvent) {
        clearSelection()
        super.mouseDown(with: event)
    }

    func dragItems(for thumb: ThumbView) -> [ShotItem] {
        guard selection.contains(thumb.item.url) else { return [thumb.item] }
        let picked = thumbs.filter { selection.contains($0.item.url) }.map(\.item)
        return picked.isEmpty ? [thumb.item] : picked
    }

    func dropInNewest() { thumbs.last?.dropIn() }

    func enterAll() {
        for (index, thumb) in thumbs.enumerated() {
            thumb.enter(after: 0.04 + Double(index) * 0.018)
        }
    }

    func debugHover(_ index: Int) {
        guard index >= 0, index < thumbs.count else {
            pointer(on: nil)
            return
        }
        pointer(on: thumbs[index])
    }

    private var effectiveGap: CGFloat {
        max(6, ShelfMetrics.gap - ShelfMetrics.shadowMargin * 2)
    }

    override var intrinsicContentSize: NSSize {
        let gap = effectiveGap
        let widths = thumbs.reduce(0) { $0 + $1.intrinsicContentSize.width + gap }
        return NSSize(width: max(0, widths - gap + ShelfMetrics.side * 2),
                      height: ShelfContentView.height)
    }

    override func layout() {
        super.layout()
        guard !thumbs.isEmpty else { return }
        let visible = superview?.bounds.width ?? bounds.width
        let originInHost = host.map { convert(NSPoint.zero, to: $0) } ?? .zero
        let gap = effectiveGap

        let total = thumbs.reduce(0) { $0 + $1.intrinsicContentSize.width }
            + gap * CGFloat(max(0, thumbs.count - 1))
        var x = total + ShelfMetrics.side * 2 <= visible
            ? (visible - total) / 2
            : ShelfMetrics.side

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for thumb in thumbs {
            let size = thumb.intrinsicContentSize
            let ropeX = originInHost.x + x + size.width / 2
            let ropeY = ShelfContentView.ropeY(x: ropeX, width: visible)
            let slope = atan(ShelfContentView.ropeSlope(x: ropeX, width: visible))
            thumb.frame = NSRect(x: x,
                                 y: ropeY + ShelfMetrics.ropeOffset - ShelfMetrics.pegHeight - ShelfMetrics.shadowMargin,
                                 width: size.width, height: size.height)
            thumb.updateTilt(slope + thumb.item.tilt)
            x += size.width + gap
        }
        CATransaction.commit()
    }

    /// Lightweight per-wave tick: updates only visible cards via GPU layer
    /// transforms without triggering view layout or CPU bitmap redraws.
    func updateWavePositions() {
        guard !thumbs.isEmpty else { return }
        let visibleWidth = superview?.bounds.width ?? bounds.width
        let visRect = visibleRect
        let originInHost = host.map { convert(NSPoint.zero, to: $0) } ?? .zero

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for thumb in thumbs {
            guard thumb.frame.maxX >= visRect.minX - 60,
                  thumb.frame.minX <= visRect.maxX + 60 else { continue }
            let ropeX = originInHost.x + thumb.frame.midX
            let ropeY = ShelfContentView.ropeY(x: ropeX, width: visibleWidth)
            let slope = atan(ShelfContentView.ropeSlope(x: ropeX, width: visibleWidth))
            let targetY = ropeY + ShelfMetrics.ropeOffset - ShelfMetrics.pegHeight - ShelfMetrics.shadowMargin
            if abs(thumb.frame.origin.y - targetY) > 0.1 {
                thumb.frame.origin.y = targetY
            }
            thumb.updateTilt(slope + thumb.item.tilt)
        }
        CATransaction.commit()
    }
}

extension ShotItem {
    var tilt: CGFloat {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in url.lastPathComponent.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        let unit = CGFloat(hash % 1000) / 1000 - 0.5
        return unit * 0.02
    }
}

/// One pegged card on the clothesline. The static paper/photo/peg bitmap is
/// cached once into a GPU `CALayer`, so wave tilting, drop-in, staggered
/// entrance, and click swing animate purely on Core Animation at 60/120fps.
final class ThumbView: NSView, NSDraggingSource {
    let item: ShotItem
    weak var strip: ThumbStrip?
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            rebuildCardLayer()
        }
    }

    var onCopy: (() -> Void)?
    var onEdit: (() -> Void)?
    var onOCR: (() -> Void)?
    var onOpen: (() -> Void)?
    var onSaveToDesktop: (() -> Void)?
    var onReveal: (() -> Void)?
    var onTrash: (() -> Void)?
    var onPin: (() -> Void)?

    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            rebuildCardLayer()
        }
    }
    private var showCopiedBadge = false {
        didSet {
            guard showCopiedBadge != oldValue else { return }
            rebuildCardLayer()
        }
    }
    private var copiedWork: DispatchWorkItem?

    private var dragged = false
    private var toggledOnDown = false
    private var pinsOnDrop = false
    private var dragStartScreen: CGPoint = .zero
    private var dragURLs: [URL] = []

    private let cardLayer = CALayer()
    private var currentTilt: CGFloat = 0
    private var cacheSize: NSSize = .zero
    private var cacheScale: CGFloat = 0

    init(item: ShotItem) {
        self.item = item
        super.init(frame: .zero)
        toolTip = item.url.lastPathComponent
        wantsLayer = true
        layer?.masksToBounds = false
        cardLayer.isGeometryFlipped = true
        cardLayer.contentsGravity = .resize
        cardLayer.masksToBounds = false
        layer?.addSublayer(cardLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let imageSize = item.thumb.size
        var height = ShelfMetrics.cardMaxHeight
        var width = height
        if imageSize.width > 0, imageSize.height > 0 {
            let aspect = imageSize.width / imageSize.height
            width = height * aspect
            if width > ShelfMetrics.cardMaxWidth {
                width = ShelfMetrics.cardMaxWidth
                height = width / aspect
            }
        }
        let m = ShelfMetrics.shadowMargin
        return NSSize(width: max(44, width).rounded() + ShelfMetrics.inset * 2 + m * 2,
                      height: max(26, height).rounded() + ShelfMetrics.inset * 2
                          + ShelfMetrics.pegHeight + ShelfMetrics.stampHeight + m * 2)
    }

    override func layout() {
        super.layout()
        let m = ShelfMetrics.shadowMargin
        let pegAnchorY = (m + ShelfMetrics.pegHeight) / max(1, bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardLayer.bounds = bounds
        cardLayer.anchorPoint = CGPoint(x: 0.5, y: pegAnchorY)
        cardLayer.position = CGPoint(x: bounds.midX, y: m + ShelfMetrics.pegHeight)
        cardLayer.transform = CATransform3DMakeRotation(currentTilt, 0, 0, 1)
        CATransaction.commit()

        let scale = window?.backingScaleFactor ?? 2
        if cacheSize != bounds.size || cacheScale != scale || cardLayer.contents == nil {
            rebuildCardLayer()
        }
    }

    func updateTilt(_ angle: CGFloat) {
        guard abs(angle - currentTilt) > 0.0005 else { return }
        currentTilt = angle
        cardLayer.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
    }

    // MARK: - GPU Core Animation Motion

    func dropIn() {
        let drop = CABasicAnimation(keyPath: "transform.translation.y")
        drop.fromValue = -58
        drop.toValue = 0
        drop.duration = 0.38
        drop.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        cardLayer.add(drop, forKey: "drop")

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) { [weak self] in
            MainActor.assumeIsolated { self?.nudge(3.2) }
        }
    }

    func enter(after delay: TimeInterval) {
        cardLayer.removeAnimation(forKey: "enter")
        let now = CACurrentMediaTime()

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0
        opacity.toValue = 1
        opacity.duration = 0.28

        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = 14
        slide.toValue = 0
        slide.duration = 0.34

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.94
        scale.toValue = 1.0
        scale.duration = 0.34

        let group = CAAnimationGroup()
        group.animations = [opacity, slide, scale]
        group.duration = 0.34
        group.beginTime = now + max(0, delay)
        group.fillMode = .backwards
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        cardLayer.add(group, forKey: "enter")
    }

    func nudge(_ degrees: CGFloat) {
        let amp = degrees * .pi / 180
        let swing = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        swing.values = [
            currentTilt,
            currentTilt + amp,
            currentTilt - amp * 0.62,
            currentTilt + amp * 0.34,
            currentTilt - amp * 0.16,
            currentTilt + amp * 0.06,
            currentTilt
        ]
        swing.keyTimes = [0, 0.14, 0.34, 0.54, 0.72, 0.88, 1.0]
        swing.duration = 0.95
        swing.timingFunction = CAMediaTimingFunction(name: .easeOut)
        cardLayer.add(swing, forKey: "swing")
    }

    private func flashCopied() {
        showCopiedBadge = true
        copiedWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.showCopiedBadge = false }
        }
        copiedWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: work)
    }

    // MARK: - Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self,
                                       userInfo: nil))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        strip?.pointer(on: self)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        strip?.pointer(on: nil)
    }

    func cancelPreview(delay: TimeInterval = 0) {
        PreviewPanel.shared.hide(after: delay)
    }

    func showPreviewNow() { showPreview() }
    func debugPreview() { showPreview() }

    private func showPreview() {
        guard !dragged, let window else { return }
        let m = ShelfMetrics.shadowMargin
        let visual = bounds.insetBy(dx: m, dy: m)
        let onScreen = window.convertToScreen(convert(visual, to: nil))
        let screen = window.screen ?? NSScreen.main
        guard let screen else { return }
        let url = item.url
        Task.detached(priority: .userInitiated) {
            guard let cg = Thumbnailer.makeCGImage(url, maxPixel: 1600) else { return }
            await MainActor.run { [weak self] in
                guard let self, !self.dragged else { return }
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                PreviewPanel.shared.show(image, url: url, near: onScreen, on: screen)
            }
        }
    }

    // MARK: - Offscreen Card Rendering (cached once per visual state)

    private func rebuildCardLayer() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        cacheSize = bounds.size
        cacheScale = scale

        let pixW = max(1, Int((bounds.width * scale).rounded()))
        let pixH = max(1, Int((bounds.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: pixW,
                                         pixelsHigh: pixH,
                                         bitsPerSample: 8,
                                         samplesPerPixel: 4,
                                         hasAlpha: true,
                                         isPlanar: false,
                                         colorSpaceName: .calibratedRGB,
                                         bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return }
        rep.size = bounds.size
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }

        NSGraphicsContext.saveGraphicsState()
        let flippedCtx = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
        NSGraphicsContext.current = flippedCtx
        ctx.cgContext.translateBy(x: 0, y: bounds.height)
        ctx.cgContext.scaleBy(x: 1, y: -1)

        let m = ShelfMetrics.shadowMargin
        let cardTop = m + ShelfMetrics.pegHeight
        let card = CGRect(x: m,
                          y: cardTop,
                          width: bounds.width - m * 2,
                          height: bounds.height - cardTop - ShelfMetrics.stampHeight - m)
        drawFrame(card)
        drawPeg(at: CGPoint(x: card.midX, y: cardTop))
        flippedCtx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardLayer.contentsScale = scale
        cardLayer.contents = rep.cgImage
        CATransaction.commit()
    }

    private func drawPeg(at point: CGPoint) {
        let scale = ShelfMetrics.scale
        let above = (11 * scale).rounded()
        let below = (6 * scale).rounded()
        let topWidth = (10 * scale).rounded()
        let bottomWidth = (7 * scale).rounded()

        let minY = point.y - above
        let maxY = point.y + below
        let midX = point.x.rounded()
        let radius = min(2.5 * scale, topWidth / 2)

        let body = NSBezierPath()
        body.move(to: NSPoint(x: midX - bottomWidth / 2, y: maxY))
        body.line(to: NSPoint(x: midX - topWidth / 2, y: minY + radius))
        body.appendArc(withCenter: NSPoint(x: midX - topWidth / 2 + radius, y: minY + radius),
                       radius: radius, startAngle: 180, endAngle: 270)
        body.line(to: NSPoint(x: midX + topWidth / 2 - radius, y: minY))
        body.appendArc(withCenter: NSPoint(x: midX + topWidth / 2 - radius, y: minY + radius),
                       radius: radius, startAngle: 270, endAngle: 360)
        body.line(to: NSPoint(x: midX + bottomWidth / 2, y: maxY))
        body.close()

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.40)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1.5)
        shadow.set()
        NSColor(calibratedRed: 0.96, green: 0.94, blue: 0.89, alpha: 1).setFill()
        body.fill()
        NSShadow().set()

        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        let shade = NSGradient(starting: NSColor(calibratedWhite: 1, alpha: 0.75),
                               ending: NSColor(calibratedWhite: 0.62, alpha: 0.5))
        shade?.draw(in: body, angle: -90)
        NSGraphicsContext.restoreGraphicsState()

        let ropeY = minY + above - ShelfMetrics.ropeOffset
        NSColor(calibratedWhite: 0.45, alpha: 0.75).setFill()
        NSBezierPath(rect: CGRect(x: midX - 0.6 * scale, y: ropeY + 1,
                                  width: 1.2 * scale, height: maxY - ropeY - 2)).fill()
        let mouth = NSBezierPath()
        mouth.move(to: NSPoint(x: midX - bottomWidth * 0.28, y: maxY))
        mouth.line(to: NSPoint(x: midX, y: maxY - below * 0.7))
        mouth.line(to: NSPoint(x: midX + bottomWidth * 0.28, y: maxY))
        NSColor(calibratedWhite: 0.93, alpha: 1).setFill()
        mouth.fill()

        let coil = CGRect(x: midX - topWidth / 2 - 0.4, y: ropeY - 1.6, width: topWidth + 0.8, height: 3.2)
        NSColor(calibratedWhite: 0.62, alpha: 1).setFill()
        NSBezierPath(roundedRect: coil, xRadius: 1.4, yRadius: 1.4).fill()
        NSColor(calibratedWhite: 0.34, alpha: 0.85).setStroke()
        for offset in [-0.8, 0.8] {
            let wire = NSBezierPath()
            wire.move(to: NSPoint(x: coil.minX, y: coil.midY + offset))
            wire.line(to: NSPoint(x: coil.maxX, y: coil.midY + offset))
            wire.lineWidth = 0.5
            wire.stroke()
        }

        NSColor(calibratedWhite: 0.28, alpha: 0.7).setStroke()
        body.lineWidth = 0.8
        body.stroke()
    }

    private func drawFrame(_ card: CGRect) {
        let outward: CGFloat = hovering ? 1 : 0
        let frameRect = card.insetBy(dx: -outward, dy: -outward)

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(hovering ? 0.52 : 0.38)
        shadow.shadowBlurRadius = hovering ? 9 : 6
        shadow.shadowOffset = NSSize(width: 0, height: hovering ? -4 : -3)
        shadow.set()

        NSColor(calibratedWhite: 0.97, alpha: 0.98).setFill()
        let frame = NSBezierPath(roundedRect: frameRect, xRadius: 8, yRadius: 8)
        frame.fill()
        NSShadow().set()

        let photo = frameRect.insetBy(dx: ShelfMetrics.inset, dy: ShelfMetrics.inset)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: photo, xRadius: 5, yRadius: 5).addClip()
        NSGraphicsContext.current?.imageInterpolation = .high
        item.thumb.draw(in: photo)
        NSGraphicsContext.restoreGraphicsState()

        NSColor.black.withAlphaComponent(hovering ? 0.22 : 0.14).setStroke()
        let border = NSBezierPath(roundedRect: frameRect, xRadius: 8, yRadius: 8)
        border.lineWidth = 1
        border.stroke()

        if isSelected {
            let ring = NSBezierPath(roundedRect: frameRect.insetBy(dx: -2.5, dy: -2.5),
                                    xRadius: 10.5, yRadius: 10.5)
            ring.lineWidth = 2.5
            FrameStyle.accent.withAlphaComponent(0.95).setStroke()
            ring.stroke()
        }

        if GIFFile.isAnimated(item.url) {
            drawMediaBadge("GIF", in: frameRect)
        } else if GIFFile.isVideo(item.url) {
            drawMediaBadge("MP4", in: frameRect)
        }

        if showCopiedBadge {
            drawCopiedOverlay(in: photo)
        }

        drawStamp(below: card)
    }

    private func drawMediaBadge(_ label: String, in card: CGRect) {
        let text = label as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 8, weight: .bold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95),
            .kern: 0.5
        ]
        let size = text.size(withAttributes: attributes)
        let plate = CGRect(x: card.maxX - size.width - 11,
                           y: card.minY + 5,
                           width: size.width + 8,
                           height: size.height + 4)
        NSColor.black.withAlphaComponent(0.62).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 3, yRadius: 3).fill()
        text.draw(at: NSPoint(x: plate.minX + 4, y: plate.minY + 2), withAttributes: attributes)
    }

    private func drawCopiedOverlay(in photo: CGRect) {
        let text = "已复制" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = text.size(withAttributes: attrs)
        let plate = CGRect(x: photo.midX - size.width / 2 - 8,
                           y: photo.midY - size.height / 2 - 4,
                           width: size.width + 16,
                           height: size.height + 8)
        NSColor(calibratedRed: 0.14, green: 0.68, blue: 0.36, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: plate, xRadius: plate.height / 2, yRadius: plate.height / 2).fill()
        text.draw(at: NSPoint(x: plate.minX + 8, y: plate.minY + 4), withAttributes: attrs)
    }

    /// Timestamp sits cleanly below the paper frame in the reserved stamp strip.
    private func drawStamp(below card: CGRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.94)
        ]
        let formatter = Calendar.current.isDateInToday(item.created) ? Self.timeOnly : Self.withDate
        let text = formatter.string(from: item.created) as NSString
        let size = text.size(withAttributes: attributes)
        let centreY = card.maxY + ShelfMetrics.stampHeight / 2 + 1
        let plate = CGRect(x: card.midX - size.width / 2 - 6,
                           y: centreY - size.height / 2 - 1.5,
                           width: size.width + 12,
                           height: size.height + 3)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: plate, xRadius: plate.height / 2, yRadius: plate.height / 2).fill()
        text.draw(at: NSPoint(x: plate.minX + 6, y: plate.minY + 1.5), withAttributes: attributes)
    }

    private static let timeOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let withDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        dragged = false
        toggledOnDown = false
        cancelPreview()
        if event.modifierFlags.contains(.command) {
            toggledOnDown = true
            strip?.toggleSelection(self)
        } else if let strip, !strip.selection.isEmpty, !strip.selection.contains(item.url) {
            strip.clearSelection()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard !dragged, !toggledOnDown else { return }
        let hadSelection = strip?.selection.isEmpty == false
        if event.clickCount >= 2 {
            onOpen?()
        } else {
            onCopy?()
            nudge(3)
            flashCopied()
        }
        if hadSelection { strip?.clearSelection() }
    }

    override func mouseDragged(with event: NSEvent) {
        dragged = true
        Shelf.shared.isDragging = true
        cancelPreview()
        pinsOnDrop = event.modifierFlags.contains(.option)
        dragStartScreen = window?.convertPoint(toScreen: event.locationInWindow) ?? .zero

        let shots = strip?.dragItems(for: self) ?? [item]
        dragURLs = shots.map(\.url)
        let draggingItems = shots.enumerated().map { index, shot -> NSDraggingItem in
            let writer: NSPasteboardWriting = pinsOnDrop
                ? PinDragItem(url: shot.url)
                : (shot.url as NSURL)
            let draggingItem = NSDraggingItem(pasteboardWriter: writer)
            let offset = CGFloat(min(index, 5)) * 6
            let dragRect = bounds.insetBy(dx: ShelfMetrics.shadowMargin, dy: ShelfMetrics.shadowMargin)
            draggingItem.setDraggingFrame(dragRect.offsetBy(dx: offset, dy: offset),
                                          contents: shot.thumb)
            return draggingItem
        }
        let session = beginDraggingSession(with: draggingItems, event: event, source: self)
        if pinsOnDrop {
            session.animatesToStartingPositionsOnCancelOrFail = false
        }
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession,
                         endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        dragged = false
        Shelf.shared.isDragging = false
        if pinsOnDrop {
            pinsOnDrop = false
            let cancelled = operation.isEmpty
                && hypot(screenPoint.x - dragStartScreen.x,
                         screenPoint.y - dragStartScreen.y) < 12
            if !cancelled {
                let urls = dragURLs.isEmpty ? [item.url] : dragURLs
                for (index, url) in urls.enumerated() {
                    let offset = CGFloat(index) * 14
                    PinController.shared.pinFile(at: url,
                                                 centeredAt: CGPoint(x: screenPoint.x + offset,
                                                                     y: screenPoint.y - offset))
                }
                strip?.clearSelection()
            }
        } else if !operation.isEmpty {
            strip?.clearSelection()
        }
        dragURLs.removeAll()
    }

    override func rightMouseDown(with event: NSEvent) {
        cancelPreview()
        Shelf.shared.isContextMenuOpen = true
        defer { Shelf.shared.isContextMenuOpen = false }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "复制") { [weak self] in
            self?.onCopy?()
            self?.flashCopied()
        })
        if !GIFFile.isVideo(item.url) {
            if !GIFFile.isAnimated(item.url) {
                menu.addItem(ClosureMenuItem(title: "标注…") { [weak self] in self?.onEdit?() })
            }
            menu.addItem(ClosureMenuItem(title: "识别文字 (OCR)") { [weak self] in self?.onOCR?() })
            menu.addItem(ClosureMenuItem(title: "贴到屏幕上") { [weak self] in self?.onPin?() })
        }
        menu.addItem(ClosureMenuItem(title: "打开") { [weak self] in self?.onOpen?() })
        menu.addItem(ClosureMenuItem(title: "保存到桌面") { [weak self] in self?.onSaveToDesktop?() })
        menu.addItem(ClosureMenuItem(title: "在访达中显示") { [weak self] in self?.onReveal?() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "移入废纸篓") { [weak self] in self?.onTrash?() })
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
