import AppKit

@MainActor
class MockLauncherTextView: NSTextView {
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    var onEdit: ((String) -> Void)?
    // Simulate AX focus on a nonactivating fixture without taking keyboard focus.
    var fixtureFocus: Bool?
    var omitFixtureOwner = false
    var reportNativeOwner = false
    var onFixtureReturn: ((NSEvent) -> Void)?
    var onFixtureEscape: ((NSEvent) -> Void)?
    var blockFocusSetting = false
    var refuseFocus = false
    var onFocusRequest: (() -> Void)?

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if onFocusRequest != nil && NSStringFromSelector(selector) == "setAccessibilityFocused:" {
            return !blockFocusSetting
        }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        // Preserve the native first responder transition. The negative
        // fixture deliberately accepts an AX request without moving focus.
        guard accessibilityFocused, let onFocusRequest else {
            super.setAccessibilityFocused(accessibilityFocused)
            return
        }
        if !refuseFocus && !blockFocusSetting { window?.makeFirstResponder(self) }
        onFocusRequest()
    }

    override func accessibilityWindow() -> Any? {
        if omitFixtureOwner { return nil }
        if reportNativeOwner { return window }
        return super.accessibilityWindow()
    }

    override func isAccessibilityFocused() -> Bool {
        fixtureFocus ?? super.isAccessibilityFocused()
    }

    override func didChangeText() {
        super.didChangeText()
        onEdit?(string)
    }

    override func keyDown(with event: NSEvent) {
        if let onFixtureReturn, event.keyCode == 36 || event.keyCode == 76 {
            onFixtureReturn(event)
            return
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Return / Keypad Enter without Shift submits the command.
        if (event.keyCode == 36 || event.keyCode == 76), !modifiers.contains(.shift) {
            onSubmit?(string)
            return
        }
        if event.keyCode == 53 {
            if let onFixtureEscape { onFixtureEscape(event); return }
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

@MainActor
final class MockLauncherPanel: NSPanel {
    private static let panelWidth: CGFloat = 510
    private static let panelHeight: CGFloat = 124
    private static let topOffset: CGFloat = 12

    private(set) var currentMode: MockLauncherMode
    private(set) var switchedFromVoiceInOpenCycle = false

    var onSubmitCommand: ((String, Bool, MockLauncherMode) -> Void)?
    var onDismiss: (() -> Void)?
    var onStopRequested: (() -> Void)?

    private let headerLabel = NSTextField(labelWithString: "")
    private let modeBadgeLabel = NSTextField(labelWithString: "")
    private let statusHintLabel = NSTextField(labelWithString: "")
    private let bodyContainer = NSView()

    private var voiceContainerView: NSView?
    private var editorScrollView: NSScrollView?
    private var editorTextView: MockLauncherTextView?

    init(initialMode: MockLauncherMode) {
        self.currentMode = initialMode
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configurePanel()
        buildLayout()
        applyMode(initialMode, focusEditor: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    func present(mode: MockLauncherMode) {
        currentMode = mode
        switchedFromVoiceInOpenCycle = false
        clearEditorText()
        applyMode(mode, focusEditor: mode != .voice)
        positionTopCenter()

        makeKeyAndOrderFront(nil)

        if let editor = editorTextView {
            makeFirstResponder(editor)
        }
    }

    func dismiss() {
        clearEditorText()
        orderOut(nil)
    }

    func showValidationError(_ message: String) {
        statusHintLabel.stringValue = message
        statusHintLabel.textColor = .systemRed
    }

    @objc private func expandVoiceButtonPressed(_ sender: Any?) {
        if currentMode == .voice {
            toggleInputMode()
        }
    }

    @objc private func sendButtonPressed(_ sender: Any?) {
        guard let editor = editorTextView else { return }
        onSubmitCommand?(editor.string, switchedFromVoiceInOpenCycle, currentMode)
    }

    @objc private func simulatedMicrophonePressed(_ sender: Any?) {
        // A wrong press would collapse the editor. Never capture real audio.
        if currentMode == .voiceWithEditor { toggleInputMode() }
    }

    func toggleInputMode() {
        let nextMode: MockLauncherMode = (currentMode == .voice) ? .text : .voice
        if currentMode == .voice && nextMode == .text {
            switchedFromVoiceInOpenCycle = true
        }
        currentMode = nextMode
        applyMode(nextMode, focusEditor: nextMode == .text)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()

        // Command + D switches between voice and text input modes, matching real Skydive.
        if flags == .command, (event.keyCode == 2 || key == "d") {
            toggleInputMode()
            return true
        }

        // Command + Shift + Period stops any active session.
        if flags == [.command, .shift], (event.keyCode == 47 || key == ".") {
            onStopRequested?()
            return true
        }

        // Route standard edit shortcuts explicitly to the active NSTextView.
        if flags == .command, let editor = editorTextView {
            switch event.keyCode {
            case 9: // V
                makeFirstResponder(editor)
                editor.paste(nil)
                return true
            case 8: // C
                editor.copy(nil)
                return true
            case 7: // X
                editor.cut(nil)
                return true
            case 0: // A
                editor.selectAll(nil)
                return true
            default:
                break
            }
        }

        if event.keyCode == 53 {
            onDismiss?()
            return true
        }

        return super.performKeyEquivalent(with: event)
    }

    private func configurePanel() {
        // Real Skydive LauncherPanel resides at CGWindowLevel 104.
        level = NSWindow.Level(rawValue: 104)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        title = "MockSkydive Launcher"
        setAccessibilityIdentifier("mock-skydive-launcher-panel")
    }

    private func buildLayout() {
        let visualEffect = NSVisualEffectView(
            frame: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight)
        )
        visualEffect.material = .hudWindow
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 16
        visualEffect.layer?.masksToBounds = true
        visualEffect.layer?.borderWidth = 1
        visualEffect.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        contentView = visualEffect

        headerLabel.stringValue = "MockSkydive"
        headerLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headerLabel.textColor = .labelColor
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        modeBadgeLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        modeBadgeLabel.textColor = .secondaryLabelColor
        modeBadgeLabel.translatesAutoresizingMaskIntoConstraints = false

        statusHintLabel.font = .systemFont(ofSize: 11)
        statusHintLabel.textColor = .tertiaryLabelColor
        statusHintLabel.translatesAutoresizingMaskIntoConstraints = false

        bodyContainer.translatesAutoresizingMaskIntoConstraints = false

        visualEffect.addSubview(headerLabel)
        visualEffect.addSubview(modeBadgeLabel)
        visualEffect.addSubview(bodyContainer)
        visualEffect.addSubview(statusHintLabel)

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: visualEffect.topAnchor, constant: 12),
            headerLabel.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 16),

            modeBadgeLabel.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            modeBadgeLabel.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -16),

            bodyContainer.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 8),
            bodyContainer.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 16),
            bodyContainer.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -16),
            bodyContainer.bottomAnchor.constraint(equalTo: statusHintLabel.topAnchor, constant: -6),

            statusHintLabel.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 16),
            statusHintLabel.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -16),
            statusHintLabel.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor, constant: -10),
        ])
    }

    private func applyMode(_ mode: MockLauncherMode, focusEditor: Bool) {
        bodyContainer.subviews.forEach { $0.removeFromSuperview() }
        voiceContainerView = nil
        editorScrollView = nil
        editorTextView = nil

        switch mode {
        case .voice:
            modeBadgeLabel.stringValue = "MODE: VOICE"
            statusHintLabel.stringValue = "语音待命状态 (可点 Expand voice input 或按 Command + D)"
            statusHintLabel.textColor = .secondaryLabelColor

            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 12
            row.translatesAutoresizingMaskIntoConstraints = false

            let pill = NSTextField(labelWithString: "Speak to MockSkydive")
            pill.font = .systemFont(ofSize: 13, weight: .regular)
            pill.textColor = .secondaryLabelColor
            pill.translatesAutoresizingMaskIntoConstraints = false

            let expandButton = NSButton(
                title: "Expand voice input",
                target: self,
                action: #selector(expandVoiceButtonPressed(_:))
            )
            expandButton.bezelStyle = .rounded
            expandButton.controlSize = .small
            expandButton.setAccessibilityLabel("Expand voice input")
            expandButton.translatesAutoresizingMaskIntoConstraints = false

            row.addArrangedSubview(pill)
            row.addArrangedSubview(expandButton)
            bodyContainer.addSubview(row)
            NSLayoutConstraint.activate([
                row.centerXAnchor.constraint(equalTo: bodyContainer.centerXAnchor),
                row.centerYAnchor.constraint(equalTo: bodyContainer.centerYAnchor),
                row.leadingAnchor.constraint(greaterThanOrEqualTo: bodyContainer.leadingAnchor),
                row.trailingAnchor.constraint(lessThanOrEqualTo: bodyContainer.trailingAnchor),
            ])
            voiceContainerView = row

        case .text, .voiceWithEditor:
            modeBadgeLabel.stringValue = mode == .voiceWithEditor ? "MODE: VOICE + TEXT" : "MODE: TEXT"
            statusHintLabel.stringValue = "粘贴或键入命令后按 Return 提交，按 Esc 取消"
            statusHintLabel.textColor = .secondaryLabelColor

            let scrollView = NSScrollView()
            scrollView.hasVerticalScroller = false
            scrollView.borderType = .bezelBorder
            scrollView.drawsBackground = true
            scrollView.backgroundColor = .textBackgroundColor
            scrollView.translatesAutoresizingMaskIntoConstraints = false

            let textView = MockLauncherTextView(frame: NSRect(x: 0, y: 0, width: 410, height: 48))
            textView.isEditable = true
            textView.isSelectable = true
            textView.isRichText = false
            textView.importsGraphics = false
            textView.allowsUndo = true
            textView.font = .systemFont(ofSize: 14)
            textView.textColor = .labelColor
            textView.backgroundColor = .textBackgroundColor
            textView.textContainerInset = NSSize(width: 6, height: 6)
            textView.isHorizontallyResizable = false
            textView.isVerticallyResizable = true
            textView.autoresizingMask = [.width]
            textView.textContainer?.widthTracksTextView = true
            textView.setAccessibilityIdentifier("mock-skydive-launcher-editor")
            textView.setAccessibilityLabel("Skydive Command Input")

            textView.onSubmit = { [weak self] raw in
                guard let self else { return }
                self.onSubmitCommand?(raw, self.switchedFromVoiceInOpenCycle, self.currentMode)
            }
            textView.onCancel = { [weak self] in
                self?.onDismiss?()
            }

            let sendButton = NSButton(
                title: "Send",
                target: self,
                action: #selector(sendButtonPressed(_:))
            )
            sendButton.bezelStyle = .rounded
            sendButton.controlSize = .small
            sendButton.setAccessibilityLabel("Send this request to Skydive")
            sendButton.translatesAutoresizingMaskIntoConstraints = false
            // Simulate a bound composer. A write that silently changes storage
            // without notifying the editor must not pass the integration test.
            sendButton.isEnabled = false
            sendButton.isHidden = true
            textView.onEdit = { [weak sendButton] text in
                let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                sendButton?.isEnabled = hasText
                sendButton?.isHidden = !hasText
            }

            scrollView.documentView = textView
            bodyContainer.addSubview(scrollView)
            let actions = NSStackView()
            actions.orientation = .horizontal
            actions.translatesAutoresizingMaskIntoConstraints = false
            if mode == .voiceWithEditor {
                let mic = NSButton(
                    title: "Mic", target: self, action: #selector(simulatedMicrophonePressed(_:))
                )
                mic.controlSize = .small
                mic.setAccessibilityLabel("Unmute microphone")
                actions.addArrangedSubview(mic)
            }
            actions.addArrangedSubview(sendButton)
            bodyContainer.addSubview(actions)
            NSLayoutConstraint.activate([
                scrollView.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
                scrollView.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: actions.leadingAnchor, constant: -8),
                scrollView.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),

                actions.centerYAnchor.constraint(equalTo: bodyContainer.centerYAnchor),
                actions.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            ])

            editorScrollView = scrollView
            editorTextView = textView

            if focusEditor {
                makeFirstResponder(textView)
            }
        }
    }

    private func clearEditorText() {
        editorTextView?.string = ""
    }

    private func positionTopCenter() {
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let originX = frame.midX - (Self.panelWidth / 2.0)
        let originY = frame.maxY - Self.panelHeight - Self.topOffset
        setFrameOrigin(NSPoint(x: round(originX), y: round(originY)))
    }
}
