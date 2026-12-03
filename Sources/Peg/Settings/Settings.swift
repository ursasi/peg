import AppKit
import ServiceManagement
import UniformTypeIdentifiers

/// Everything the user can change, remembered between launches.
enum Prefs {
    enum Format: String, CaseIterable {
        case png, jpeg

        var title: String {
            switch self {
            case .png: return "PNG 无损"
            case .jpeg: return "JPEG 小体积"
            }
        }

        var utType: UTType {
            switch self {
            case .png: return .png
            case .jpeg: return .jpeg
            }
        }

        var fileExtension: String {
            switch self {
            case .png: return "png"
            case .jpeg: return "jpg"
            }
        }
    }

    static var defaultFolder: URL {
        let base = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("Peg", isDirectory: true)
    }

    static var folderURL: URL {
        get {
            let path = UserDefaults.standard.string(forKey: "saveFolder") ?? defaultFolder.path
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set {
            UserDefaults.standard.set(newValue.path, forKey: "saveFolder")
        }
    }

    static func ensureFolder() -> URL {
        let url = folderURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var format: Format {
        get { Format(rawValue: UserDefaults.standard.string(forKey: "saveFormat") ?? "png") ?? .png }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "saveFormat") }
    }

    static var recordFormat: RecordFormat {
        get { RecordFormat(rawValue: UserDefaults.standard.string(forKey: "recordFormat") ?? "gif") ?? .gif }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "recordFormat") }
    }

    /// 0.5 ... 1.0, only used for JPEG.
    static var quality: Double {
        get {
            let value = UserDefaults.standard.double(forKey: "saveQuality")
            return value > 0 ? value : 0.92
        }
        set { UserDefaults.standard.set(newValue, forKey: "saveQuality") }
    }

    /// Days to keep shots on disk; 0 means keep everything.
    static var historyDays: Int {
        get {
            UserDefaults.standard.object(forKey: "historyDays") == nil
                ? 7
                : UserDefaults.standard.integer(forKey: "historyDays")
        }
        set { UserDefaults.standard.set(newValue, forKey: "historyDays") }
    }

    static var showInDock: Bool {
        get { UserDefaults.standard.bool(forKey: "showInDock") }
        set { UserDefaults.standard.set(newValue, forKey: "showInDock") }
    }

    static var roundedCorners: Bool {
        get { UserDefaults.standard.object(forKey: "roundedCorners") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "roundedCorners") }
    }

    static var autoCopy: Bool {
        get { UserDefaults.standard.object(forKey: "autoCopy") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoCopy") }
    }

    static var sessionLimit: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: "sessionLimit")
            return stored == 10 || stored == 30 || stored == 50 ? stored : 30
        }
        set { UserDefaults.standard.set(newValue, forKey: "sessionLimit") }
    }

    static var captureSelf: Bool {
        get { UserDefaults.standard.object(forKey: "captureSelf") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "captureSelf") }
    }
}

final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Settings window: storage, image/recording formats, launch at login, clothesline,
/// and customizable shortcuts with live conflict detection.
@MainActor
final class SettingsWindow: NSWindowController {
    static let shared = SettingsWindow()

    private let folderLabel = NSTextField(labelWithString: "")
    private let formatControl = NSSegmentedControl(labels: Prefs.Format.allCases.map { $0.title },
                                                   trackingMode: .selectOne,
                                                   target: nil,
                                                   action: nil)
    private let recordFormatControl = NSSegmentedControl(labels: RecordFormat.allCases.map { $0.title },
                                                         trackingMode: .selectOne,
                                                         target: nil,
                                                         action: nil)
    private let qualityRow = NSStackView()
    private let qualitySlider = NSSlider(value: Prefs.quality, minValue: 0.5, maxValue: 1, target: nil, action: nil)
    private let qualityLabel = NSTextField(labelWithString: "")
    private let launchAtLoginCheck = NSButton(checkboxWithTitle: "登录 macOS 时自动启动 Peg", target: nil, action: nil)
    private let copyCheck = NSButton(checkboxWithTitle: "截图后自动复制到剪贴板", target: nil, action: nil)
    private let roundCheck = NSButton(checkboxWithTitle: "截图四角改成圆角", target: nil, action: nil)
    private let selfCheck = NSButton(checkboxWithTitle: "截图也拍下 Peg 自己的窗口", target: nil, action: nil)
    private var shortcutButtons: [ShortcutAction: ShortcutRecorderButton] = [:]
    private let conflictBanner = NSTextField(wrappingLabelWithString: "")
    private let retentionPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let replayPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let lineSizeControl = NSSegmentedControl(labels: LineSize.allCases.map { $0.title },
                                                      trackingMode: .selectOne,
                                                      target: nil,
                                                      action: nil)
    private let dwellPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let lingerPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let stack = NSStackView()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 510, height: 820),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = "Peg 设置"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 420)
        window.maxSize = NSSize(width: 600, height: 1400)
        if let visible = NSScreen.main?.visibleFrame,
           let frame = window.contentView?.frame {
            let limit = visible.height - 24
            if frame.height > limit {
                window.setContentSize(NSSize(width: frame.width, height: limit))
            }
        }
        window.center()
        super.init(window: window)
        buildUI()
        fitToContent()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let scroller = NSScrollView()
        scroller.translatesAutoresizingMaskIntoConstraints = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.drawsBackground = false
        scroller.borderType = .noBorder
        content.addSubview(scroller)

        let document = SettingsDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroller.documentView = document

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            scroller.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroller.topAnchor.constraint(equalTo: content.topAnchor),
            scroller.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroller.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -22)
        ])

        // Storage folder.
        let folderTitle = sectionLabel("保存位置")
        folderLabel.font = .systemFont(ofSize: 11)
        folderLabel.textColor = .secondaryLabelColor
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let choose = NSButton(title: "选择…", target: self, action: #selector(chooseFolder))
        let reveal = NSButton(title: "打开", target: self, action: #selector(revealFolder))
        let folderRow = NSStackView(views: [folderLabel, NSView(), choose, reveal])
        folderRow.orientation = .horizontal
        folderRow.spacing = 8

        // Screenshot & recording formats.
        let formatTitle = sectionLabel("保存格式")
        formatControl.target = self
        formatControl.action = #selector(formatChanged)
        formatControl.segmentStyle = .rounded

        qualitySlider.target = self
        qualitySlider.action = #selector(qualityChanged)
        qualitySlider.isContinuous = true
        qualitySlider.widthAnchor.constraint(equalToConstant: 220).isActive = true
        qualityLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        qualityLabel.textColor = .secondaryLabelColor
        qualityRow.setViews([NSTextField(labelWithString: "质量"), qualitySlider, qualityLabel], in: .leading)
        qualityRow.orientation = .horizontal
        qualityRow.spacing = 10

        recordFormatControl.target = self
        recordFormatControl.action = #selector(recordFormatChanged)
        recordFormatControl.segmentStyle = .rounded
        recordFormatControl.setWidth(110, forSegment: 0)
        recordFormatControl.setWidth(110, forSegment: 1)
        let recordRow = Self.shelfRow("录屏格式", control: recordFormatControl, tail: "MP4 支持 30fps、体积更小")

        // History retention.
        let historyTitle = sectionLabel("历史保留")
        replayPopup.addItems(withTitles: ["10 张", "30 张", "50 张"])
        replayPopup.target = self
        replayPopup.action = #selector(replayChanged)
        let replayHint = NSTextField(labelWithString: "标注时可回看最近的截图（超出即删除）")
        replayHint.font = .systemFont(ofSize: 11)
        replayHint.textColor = .secondaryLabelColor
        let replayRow = NSStackView(views: [replayPopup, replayHint])
        replayRow.orientation = .horizontal
        replayRow.spacing = 8

        retentionPopup.addItems(withTitles: ["3 天", "7 天", "30 天", "90 天", "永久保留"])
        retentionPopup.target = self
        retentionPopup.action = #selector(retentionChanged)
        let retentionHint = NSTextField(labelWithString: "之后的截图会自动移到废纸篓")
        retentionHint.font = .systemFont(ofSize: 11)
        retentionHint.textColor = .secondaryLabelColor
        let retentionRow = NSStackView(views: [retentionPopup, retentionHint])
        retentionRow.orientation = .horizontal
        retentionRow.spacing = 10

        // General & clipboard.
        let generalTitle = sectionLabel("常规与剪贴板")
        launchAtLoginCheck.target = self
        launchAtLoginCheck.action = #selector(launchAtLoginChanged)
        copyCheck.target = self
        copyCheck.action = #selector(copyChanged)
        roundCheck.target = self
        roundCheck.action = #selector(roundChanged)
        selfCheck.target = self
        selfCheck.action = #selector(selfChanged)

        // Clothesline.
        let shelfTitle = sectionLabel("晾图绳")
        lineSizeControl.target = self
        lineSizeControl.action = #selector(lineSizeChanged)
        lineSizeControl.segmentStyle = .rounded
        lineSizeControl.setWidth(58, forSegment: 0)
        lineSizeControl.setWidth(58, forSegment: 1)
        lineSizeControl.setWidth(58, forSegment: 2)

        dwellPopup.addItems(withTitles: ShelfMetrics.dwellTitles)
        dwellPopup.target = self
        dwellPopup.action = #selector(dwellChanged)
        lingerPopup.addItems(withTitles: ShelfMetrics.lingerTitles)
        lingerPopup.target = self
        lingerPopup.action = #selector(lingerChanged)

        let sizeRow = Self.shelfRow("大小", control: lineSizeControl, tail: nil)
        let dwellRow = Self.shelfRow("悬停屏幕最上端", control: dwellPopup, tail: "后出现")
        let lingerRow = Self.shelfRow("指针离开", control: lingerPopup, tail: "后收起")

        // Shortcuts.
        let shortcutTitle = sectionLabel("快捷键")
        conflictBanner.font = .systemFont(ofSize: 11, weight: .medium)
        conflictBanner.textColor = .systemRed
        conflictBanner.isHidden = true

        var shortcutRows: [NSView] = []
        for action in ShortcutAction.allCases {
            let label = NSTextField(labelWithString: action.title)
            label.font = .systemFont(ofSize: 12)
            let button = ShortcutRecorderButton(shortcut: ShortcutStore.shortcut(for: action),
                                                allowsBareKey: action.allowsBareKey)
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 138).isActive = true
            button.onCapture = { [weak self] captured in
                self?.capture(captured, for: action)
            }
            shortcutButtons[action] = button
            let row = NSStackView(views: [label, NSView(), button])
            row.orientation = .horizontal
            row.spacing = 8
            shortcutRows.append(row)
        }

        let resetShortcuts = NSButton(title: "恢复默认", target: self, action: #selector(resetShortcuts))
        resetShortcuts.bezelStyle = .inline
        resetShortcuts.controlSize = .small
        let resetRow = NSStackView(views: [resetShortcuts, NSView()])
        resetRow.orientation = .horizontal

        let note = NSTextField(wrappingLabelWithString:
            "标注时 1–9 选工具 · E 识字 · P 贴图 · L 长截图 · ⏎ 完成\n贴图上 滚轮缩放 · ⌘+滚轮调透明度 · 双击关闭")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor

        for view in [folderTitle, folderRow,
                     formatTitle, formatControl, qualityRow, recordRow,
                     historyTitle, retentionRow, replayRow,
                     generalTitle, launchAtLoginCheck, copyCheck, roundCheck, selfCheck,
                     shelfTitle, sizeRow, dwellRow, lingerRow,
                     shortcutTitle, conflictBanner] + shortcutRows + [resetRow, note] {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func sectionLabel(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        return label
    }

    private static func shelfRow(_ title: String, control: NSView, tail: String?) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        var views: [NSView] = [label, control]
        if let tail {
            let hint = NSTextField(labelWithString: tail)
            hint.font = .systemFont(ofSize: 11)
            hint.textColor = .secondaryLabelColor
            views.append(hint)
        }
        views.append(NSView())
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    private func fitToContent() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let wanted = stack.fittingSize.height + 42
        let cap = (NSScreen.main?.visibleFrame.height ?? 900) - 24
        let height = min(max(wanted, 360), max(360, cap))
        guard abs(content.frame.height - height) > 1 else { return }
        window.setContentSize(NSSize(width: content.frame.width, height: height))
        window.center()
    }

    private func refresh() {
        folderLabel.stringValue = (Prefs.folderURL.path as NSString).abbreviatingWithTildeInPath
        formatControl.selectedSegment = Prefs.format == .png ? 0 : 1
        formatControl.setWidth(110, forSegment: 0)
        formatControl.setWidth(110, forSegment: 1)
        recordFormatControl.selectedSegment = Prefs.recordFormat == .gif ? 0 : 1
        qualitySlider.doubleValue = Prefs.quality
        qualityLabel.stringValue = "\(Int((Prefs.quality * 100).rounded()))%"
        qualityRow.isHidden = Prefs.format != .jpeg
        let days = Prefs.historyDays
        retentionPopup.selectItem(at: days == 0 ? 4 : days <= 3 ? 0 : days <= 7 ? 1 : days <= 30 ? 2 : 3)
        replayPopup.selectItem(at: Prefs.sessionLimit == 10 ? 0 : Prefs.sessionLimit == 50 ? 2 : 1)
        launchAtLoginCheck.state = SMAppService.mainApp.status == .enabled ? .on : .off
        copyCheck.state = Prefs.autoCopy ? .on : .off
        roundCheck.state = Prefs.roundedCorners ? .on : .off
        selfCheck.state = Prefs.captureSelf ? .on : .off
        lineSizeControl.selectedSegment = LineSize.allCases.firstIndex(of: ShelfMetrics.lineSize) ?? 1
        dwellPopup.selectItem(at: Self.nearestIndex(of: ShelfMetrics.dwell, in: ShelfMetrics.dwellChoices))
        lingerPopup.selectItem(at: Self.nearestIndex(of: ShelfMetrics.linger, in: ShelfMetrics.lingerChoices))
        refreshShortcutTitles()
    }

    private static func nearestIndex(of value: TimeInterval, in choices: [TimeInterval]) -> Int {
        choices.enumerated().min { abs($0.element - value) < abs($1.element - value) }?.offset ?? 0
    }

    @objc private func launchAtLoginChanged() {
        let enable = launchAtLoginCheck.state == .on
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLoginCheck.state = SMAppService.mainApp.status == .enabled ? .on : .off
            let alert = NSAlert()
            alert.messageText = enable ? "无法开启登录自启动" : "无法关闭登录自启动"
            alert.informativeText = "\(error.localizedDescription)\n可在「系统设置 → 通用 → 登录项」里手动管理。"
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    @objc private func recordFormatChanged() {
        let formats = RecordFormat.allCases
        let index = max(0, min(formats.count - 1, recordFormatControl.selectedSegment))
        Prefs.recordFormat = formats[index]
    }

    @objc private func lineSizeChanged() {
        let sizes = LineSize.allCases
        let index = max(0, min(sizes.count - 1, lineSizeControl.selectedSegment))
        Shelf.shared.setSize(sizes[index])
        AppDelegate.shared?.refreshLineSizeItems()
    }

    @objc private func dwellChanged() {
        let choices = ShelfMetrics.dwellChoices
        ShelfMetrics.dwell = choices[max(0, min(choices.count - 1, dwellPopup.indexOfSelectedItem))]
    }

    @objc private func lingerChanged() {
        let choices = ShelfMetrics.lingerChoices
        ShelfMetrics.linger = choices[max(0, min(choices.count - 1, lingerPopup.indexOfSelectedItem))]
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = Prefs.folderURL
        panel.prompt = "选这个文件夹"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Prefs.folderURL = url
        _ = Prefs.ensureFolder()
        AppDelegate.shared?.storageFolderChanged()
        refresh()
    }

    @objc private func revealFolder() {
        NSWorkspace.shared.open(Prefs.ensureFolder())
    }

    @objc private func formatChanged() {
        Prefs.format = formatControl.selectedSegment == 0 ? .png : .jpeg
        refresh()
    }

    @objc private func qualityChanged() {
        Prefs.quality = qualitySlider.doubleValue
        qualityLabel.stringValue = "\(Int((Prefs.quality * 100).rounded()))%"
    }

    @objc private func replayChanged() {
        let values = [10, 30, 50]
        Prefs.sessionLimit = values[max(0, min(2, replayPopup.indexOfSelectedItem))]
        SessionStore.prune()
    }

    @objc private func retentionChanged() {
        let values = [3, 7, 30, 90, 0]
        Prefs.historyDays = values[max(0, min(4, retentionPopup.indexOfSelectedItem))]
        _ = HistoryStore.purge()
    }

    private func capture(_ shortcut: Shortcut?, for action: ShortcutAction) {
        guard let shortcut else {
            shortcutButtons[action]?.setShortcut(ShortcutStore.shortcut(for: action))
            return
        }
        guard ShortcutStore.set(shortcut, for: action) else {
            NSSound.beep()
            let owner = ShortcutStore.bindings.first { $0.value == shortcut }?.key
            let alert = NSAlert()
            alert.messageText = "这个快捷键已经被「\(owner?.title ?? "其它动作")」占用"
            alert.addButton(withTitle: "好")
            alert.runModal()
            shortcutButtons[action]?.setShortcut(ShortcutStore.shortcut(for: action))
            return
        }
        AppDelegate.shared?.reloadHotKeys()
        refreshShortcutTitles()
    }

    @objc private func resetShortcuts() {
        ShortcutStore.reset()
        AppDelegate.shared?.reloadHotKeys()
        refreshShortcutTitles()
    }

    private func refreshShortcutTitles() {
        let failed = Set(HotKeyCenter.shared.failed)
        for action in ShortcutAction.allCases {
            shortcutButtons[action]?.setShortcut(ShortcutStore.shortcut(for: action))
            shortcutButtons[action]?.isConflicted = failed.contains(action)
        }
        if failed.isEmpty {
            conflictBanner.isHidden = true
        } else {
            let names = HotKeyCenter.shared.failed.map(\.title).joined(separator: "、")
            conflictBanner.stringValue = "⚠︎ 以下快捷键被系统或其他应用占用，未能生效：\(names)"
            conflictBanner.isHidden = false
        }
    }

    @objc private func roundChanged() {
        Prefs.roundedCorners = roundCheck.state == .on
    }

    @objc private func copyChanged() {
        Prefs.autoCopy = copyCheck.state == .on
    }

    @objc private func selfChanged() {
        Prefs.captureSelf = selfCheck.state == .on
        AppDelegate.shared?.refreshCaptureSelfItem()
    }
}
