import AppKit

/// NSTextView reports AXFocused as writable even when its setter selector
/// is disabled. Only this negative fixture overrides the legacy AX query.
@MainActor
final class MockFocusLockedTextView: MockLauncherTextView {
    @available(macOS, deprecated: 10.10)
    override func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        if attribute.rawValue == kAXFocusedAttribute { return false }
        return super.accessibilityIsAttributeSettable(attribute)
    }
}

/// A visible, nonactivating text strip. Initially the window itself, not the
/// editor, is the first responder. No voice or recording session is created.
extension MockVoiceControls {
    /// A collapsed strip can expose only a passive view tree. No text field
    /// exists here, so the fixture cannot claim that a draft has been checked.
    func mountDormantBar(in window: NSPanel, companion: NSPanel) {
        guard let content = window.contentView, let other = companion.contentView?.subviews.first else { return }
        func expose(_ node: NSView, _ items: [NSView] = []) {
            node.setAccessibilityChildren(items)
            node.setAccessibilityChildrenInNavigationOrder(items)
        }
        expose(other)
        companion.setAccessibilityChildren([other])
        companion.setAccessibilityChildrenInNavigationOrder([other])
        let empty = element(.group, frame: other.bounds, in: content)
        expose(empty)
        let root = element(.group, frame: content.bounds, in: content)
        let region = element(.group, frame: CGRect(x: 100, y: 6, width: 308, height: 104), in: root)
        expose(region)
        let x = fixture == .controlsIdleShellShifted ? 148 : 134
        let bar = element(.group, frame: CGRect(x: x, y: 40, width: 240, height: 36), in: root)
        expose(bar)
        if fixture == .controlsIdleShellAction {
            bar.onPress = { [weak self] in self?.record("unexpectedButton") }
        }
        var children: [NSView] = [region, bar]
        for _ in 0..<3 {
            let leaf = element(.unknown, frame: .zero, in: root)
            expose(leaf)
            children.append(leaf)
        }
        if fixture == .controlsIdleShellPrompt {
            let prompt = element(.staticText, frame: root.bounds, in: root)
            prompt.setAccessibilityValue("Continue to resume")
            expose(prompt)
            children.append(prompt)
        }
        expose(root, children)
        window.setAccessibilityChildren([empty, root])
        window.setAccessibilityChildrenInNavigationOrder([empty, root])
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        record(window.firstResponder === window ? "dormant" : "focusFailure")
    }

    func mountIdleComposer(editor: MockLauncherTextView, in window: NSPanel) {
        guard let content = window.contentView, let scroll = editor.enclosingScrollView else { return }
        let empty = CGRect(x: 2, y: 2, width: 8, height: 8)
        if !fixture.isThin { element(.group, frame: empty, in: content).setAccessibilityChildren([]) }
        let root = element(.group, frame: content.bounds, in: content)
        let overlay = fixture.isThin ? CGRect(x: 101, y: 6, width: 308, height: 104) : empty
        element(.group, frame: overlay, in: root).setAccessibilityChildren([])
        let frame = fixture.isThin ? CGRect(x: 135, y: 40, width: 240, height: 36)
            : CGRect(x: 40, y: 36, width: 429, height: 36)
        let bar = element(.group, frame: frame, in: root)
        let hint = element(.staticText, frame: CGRect(x: 12, y: 8, width: 150, height: 20), in: bar)
        hint.setAccessibilityChildren([])
        hint.setAccessibilityValue("Control computer")
        let container = scroll.superview
        scroll.removeFromSuperview()
        container?.removeFromSuperview()
        scroll.frame = CGRect(x: 12, y: 8, width: 188, height: 20)
        bar.addSubview(scroll)
        editor.setAccessibilityPlaceholderValue(fixture == .controlsIdleVoiceWrongHint ? "Other editor" : "Control computer")
        editor.blockFocusSetting = fixture == .controlsIdleLocked
        editor.refuseFocus = fixture == .controlsIdleRefuseFocus
        let draft = "保留原有草稿 🌊"
        switch fixture {
        case .controlsIdleDraft, .controlsIdleVoiceDraft, .controlsIdleWakeDraft, .controlsIdleShellWakeDraft:
            editor.string = draft
        case .controlsIdleVoiceBlank: editor.string = " \n"
        case .controlsIdleVoiceZeroWidth: editor.string = "\u{200B}"
        default: break
        }
        if fixture == .controlsIdleVoicePaused || fixture == .controlsIdleVoiceUnmutePaused {
            let resume = element(.staticText, frame: CGRect(x: 164, y: 8, width: 180, height: 20), in: bar)
            resume.setAccessibilityChildren([])
            resume.setAccessibilityValue("Continue to resume")
        }

        func addButton(_ label: String, edge: CGFloat, help: String? = nil) -> Leaf {
            let bounds = CGRect(x: (fixture.isThin ? 222 : 400) - edge / 2, y: 18 - edge / 2, width: edge, height: edge)
            let item = element(.button, frame: bounds, in: bar)
            item.setAccessibilityChildren([])
            item.setAccessibilityLabel(label)
            item.setAccessibilityHelp(help)
            item.setAccessibilityEnabled(true)
            item.onPress = { [weak self] in self?.record("unexpectedButton") }
            return item
        }
        let stop = addButton("Stop Skydive", edge: 8.4)
        let speak: String = switch fixture {
        case .controlsIdleActive: "Mute microphone"
        case .controlsIdleLaunchConnecting: "Cancel voice connection"
        case _ where fixture.startsMuted: "Unmute microphone"
        case .controlsIdleUnknown: "Other action"
        default: "Speak to Skydive"
        }
        let help = fixture == .controlsIdleConflict ? "Send this request to Skydive" : speak
        let voice = addButton(speak, edge: 24, help: help)
        for i in 0..<(fixture.hasUsageNotice ? 2 : 3) {
            let r = CGRect(x: 16 + i * 20, y: 8, width: 16, height: 16)
            element(.unknown, frame: fixture.isThin ? .zero : r, in: root).setAccessibilityChildren([])
        }

        if fixture.isIdleVoice {
            configureVoiceSwitch(voice: voice, stop: stop, editor: editor, window: window)
        }
        if fixture.isThin {
            window.setAccessibilityChildren([root])
            window.setAccessibilityChildrenInNavigationOrder([root])
            if (fixture.isIdleClose || didReceiveClick) && fixture != .controlsIdleShellWakeNoClose {
                if fixture == .controlsIdleShellWakeTakeover { simulateTakeover() }
                let holder = element(.group, frame: CGRect(x: 118, y: 49, width: 44, height: 44), in: root)
                hideHolder = holder
                let hide = element(.button, frame: CGRect(x: 12, y: 12, width: 20, height: 20), in: holder)
                hide.setAccessibilityIdentifier("mock-idle-hide")
                hide.setAccessibilityLabel("Stop and hide composer")
                hide.setAccessibilityHelp(fixture == .controlsIdleCloseConflict ? "Stop Skydive" : "Stop and hide composer")
                hide.setAccessibilityEnabled(true)
                hide.setAccessibilityChildren([])
                hide.onPress = { [weak self] in self?.record("unexpectedHide") }
            }
        } else if fixture != .controlsIdleNoKey {
            window.makeKeyAndOrderFront(nil)
        }
        if fixture == .controlsIdleFocused || fixture == .controlsIdleVoiceFocused ||
            fixture == .controlsIdleVoiceFocusedSwap {
            window.makeFirstResponder(editor)
        } else if fixture == .controlsIdleOtherFocus || fixture == .controlsIdleVoiceOtherFocus {
            voice.allowsFocus = true
            window.makeFirstResponder(voice)
        } else {
            window.makeFirstResponder(nil)
        }
        bindIdleEditor(editor, in: window, voice: voice)
        record("visible")
    }

    func bindIdleEditor(_ editor: MockLauncherTextView, in window: NSPanel, voice: Leaf) {
        editor.onFocusRequest = { [weak self, weak editor, weak window] in
            guard let self, let editor, let window else { return }
            if fixture == .controlsIdleRefuseFocus {
                record("focusDeclined")
                return
            }
            checkTransitionTiming()
            record(window.firstResponder === editor ? "focused" : "focusFailure")
            if fixture == .controlsIdleNewDraft || fixture == .controlsIdleVoiceNewDraft {
                editor.string = "保留原有草稿 🌊"
                record("draft")
            }
        }
        editor.onEdit = { [weak self, weak editor, weak window, weak voice] text in
            guard let self, let editor, let window, !text.isEmpty else { return }
            checkTransitionTiming()
            checkForeground()
            record(window.firstResponder === editor ? "edited" : "unfocusedEdit")
            if fixture.resizesAfterWrite { startCompanionAnimation?(editor) }
            if fixture == .controlsIdleVoiceChanged {
                editor.string = "模拟输入框内容变更"
                record("changed")
            }
            if fixture == .controlsIdleVoiceBackToText, let voice {
                voiceActive = false
                voice.setAccessibilityLabel("Speak to Skydive")
                voice.setAccessibilityHelp("Speak to Skydive")
                record("becameText")
            }
            if fixture == .controlsIdleFocusLost || fixture == .controlsIdleVoiceLostFocus {
                window.makeFirstResponder(nil)
                record("lost")
            }
        }
    }

    /// A test cursor may be moved only in a disposable VirtualMac test run.
    /// The fixture never moves it to the target or clicks on the test's behalf.
    private func simulateTakeover() {
        var model = [CChar](repeating: 0, count: 128)
        var size = model.count
        guard let side = ProcessInfo.processInfo.environment["ALWAYSDIVE_VM_CURSOR_TEST"],
              side == "above" || side == "below",
              sysctlbyname("hw.model", &model, &size, nil, 0) == 0,
              model.withUnsafeBufferPointer({ String(cString: $0.baseAddress!).hasPrefix("VirtualMac") })
        else { record("unsafeEnvironment"); return }
        let centre = CGDisplayBounds(CGMainDisplayID())
        let moved = CGWarpMouseCursorPosition(CGPoint(x: centre.midX, y: centre.midY + (side == "below" ? 73 : -73)))
        record(moved == .success ? "takeover" : "moveFailure")
    }
}
