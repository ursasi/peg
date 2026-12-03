import AppKit

/// A button that records the next key combination pressed. Only one recorder
/// may be armed at a time, and global Carbon hot keys are suspended while
/// listening so pressing an existing combination does not trigger a capture.
final class ShortcutRecorderButton: NSButton {
    @MainActor private static weak var activeRecorder: ShortcutRecorderButton?

    var onCapture: ((Shortcut?) -> Void)?
    let allowsBareKey: Bool

    var isConflicted = false {
        didSet { refreshTitle() }
    }

    private var isRecording = false {
        didSet { refreshTitle() }
    }
    private var shortcut: Shortcut = Shortcut(keyCode: 0, modifiers: 0)
    private var localMonitor: Any?

    init(shortcut: Shortcut, allowsBareKey: Bool = false) {
        self.shortcut = shortcut
        self.allowsBareKey = allowsBareKey
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(beginRecording)
        focusRingType = .none
        refreshTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func setShortcut(_ shortcut: Shortcut) {
        self.shortcut = shortcut
        refreshTitle()
    }

    private func refreshTitle() {
        if isRecording {
            title = "按下新的快捷键…"
            contentTintColor = .controlAccentColor
            toolTip = "按 Esc 取消录制"
        } else if isConflicted {
            title = "⚠︎ \(shortcut.display)"
            contentTintColor = .systemRed
            toolTip = "该快捷键与系统或其他应用冲突，请点击更换"
        } else {
            title = shortcut.display
            contentTintColor = .labelColor
            toolTip = allowsBareKey ? "点击录制快捷键（支持单键）" : "点击录制快捷键（支持组合键或 F1–F12）"
        }
    }

    @objc private func beginRecording() {
        guard !isRecording else {
            stopRecording()
            return
        }
        if let other = Self.activeRecorder, other !== self {
            other.stopRecording()
        }
        Self.activeRecorder = self
        isRecording = true
        HotKeyCenter.shared.suspend()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            self.finish(event)
            return nil
        }
    }

    private func finish(_ event: NSEvent) {
        stopRecording()
        if event.keyCode == 53 { // Esc cancels
            onCapture?(nil)
            return
        }
        let modifiers = Shortcut.carbonModifiers(from: event.modifierFlags)
        let captured = Shortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        let usable = allowsBareKey || captured.isUsable
        guard usable else {
            NSSound.beep()
            onCapture?(nil)
            return
        }
        shortcut = captured
        refreshTitle()
        onCapture?(captured)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopRecording() }
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        if Self.activeRecorder === self { Self.activeRecorder = nil }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
        HotKeyCenter.shared.resume()
    }

    deinit {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }
}
