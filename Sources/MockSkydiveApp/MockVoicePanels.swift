import AppKit

/// Optional voice-panel regressions. Only the voice control fixtures create
/// a nonactivating key panel for real Return events. None record sound.
@MainActor
final class MockVoicePanels {
    private final class VoiceScrollView: NSScrollView {
        var onPress: (() -> Void)?
        weak var alternateWindow: NSWindow?

        override func accessibilityWindow() -> Any? {
            alternateWindow ?? super.accessibilityWindow()
        }

        override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
            if NSStringFromSelector(selector) == "accessibilityPerformPress" { return onPress != nil }
            return super.isAccessibilitySelectorAllowed(selector)
        }

        override func accessibilityPerformPress() -> Bool {
            guard let onPress else { return false }
            onPress()
            return true
        }
    }
    private final class Panel: NSPanel {
        var allowsKey = false
        var previousAXFrame: CGRect?
        override func accessibilityFrame() -> NSRect { previousAXFrame ?? super.accessibilityFrame() }
        var receivedClick: ((Bool) -> Void)?
        private var receivedDown = false
        override var canBecomeKey: Bool { allowsKey }
        override var canBecomeMain: Bool { false }

        override func sendEvent(_ event: NSEvent) {
            guard let receivedClick, event.type == .leftMouseDown || event.type == .leftMouseUp else {
                return super.sendEvent(event)
            }
            // Require a real down/up pair delivered to this NSPanel. Both the
            // collapsed and mounted editor centres fall within this region.
            let clean = event.window === self && event.clickCount == 1 &&
                event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty &&
                CGRect(x: 222, y: 49, width: 50, height: 18).contains(event.locationInWindow)
            if event.type == .leftMouseDown {
                if receivedDown || !clean { receivedClick(false) }
                receivedDown = clean
            } else {
                let valid = clean && receivedDown
                receivedDown = false
                receivedClick(valid)
            }
        }
    }

    var onSubmitCommand: ((String, Bool, MockLauncherMode) -> Void)?
    var onFixtureEscape: ((NSEvent) -> Void)?
    private let fixture: MockPanelFixture
    private let controls: MockVoiceControls?
    private var windows: [NSPanel] = []
    private var mountTask: Task<Void, Never>?
    private weak var companionPanel: NSPanel?
    private(set) var expansionCount = 0
    private var fields: [NSButton: MockLauncherTextView] = [:]

    init(fixture: MockPanelFixture, log: URL) {
        self.fixture = fixture
        controls = fixture.hasVoiceControls ? MockVoiceControls(fixture: fixture, log: log) : nil
    }

    func observeReopen() {
        if fixture.isIdleComposer || fixture == .controlsTextSingle { controls?.record("unexpectedReopen") }
    }

    func present() {
        dismiss()
        expansionCount = 0
        let screen = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = CGPoint(x: round(screen.midX - 255), y: screen.maxY - 121)
        if fixture.isIdleComposer {
            if fixture.hasBackdrop { addBackground(screen: screen) }
            let main = panel("main", frame: CGRect(origin: origin, size: CGSize(width: 509, height: 116)))
            let companion = emptyCompanion(screen: screen, origin: origin)
            if fixture.resizesAfterWrite, let auxiliary = companion as? Panel {
                controls?.startCompanionAnimation = { [weak self, weak auxiliary] editor in
                    guard let self, let auxiliary else { return }
                    resizeComposer(editor, companion: auxiliary)
                }
            }
            if fixture == .controlsIdleVoiceFolded {
                controls?.foldVoice = { [weak self, weak main, weak companion] in
                    guard let self, let main, let companion else { return }
                    main.contentView?.subviews.forEach { $0.removeFromSuperview() }
                    main.makeFirstResponder(nil)
                    controls?.mountFolded(in: main) { [weak self, weak main, weak companion] in
                        guard let self, let main, let companion else { return }
                        expansionCount += 1
                        controls?.record("expand")
                        guard expansionCount == 1 else { return }
                        controls?.voiceExpanded = true
                        main.contentView?.subviews.forEach { $0.removeFromSuperview() }
                        addEditor(to: main, id: "primary", companion: companion)
                    }
                }
            }
            controls?.voicePresented = { [weak self, weak main] in
                guard let self, let panel = main as? Panel else { return }
                panel.allowsKey = true
                // Voice startup may make the panel key. The application must
                // still acquire the editor on its own before submitting.
                if !panel.isKeyWindow {
                    panel.makeKeyAndOrderFront(nil)
                    panel.makeFirstResponder(nil)
                }
                if fixture == .controlsIdleVoiceInterrupted {
                    let task = self.panel("cursor", frame: CGRect(x: screen.midX, y: screen.midY, width: 28, height: 40), level: 105)
                    task.setAccessibilityChildren([])
                    controls?.record("working")
                }
                simulatePanelTransition(panel, screen: screen)
            }
            if fixture.isThin, let panel = main as? Panel {
                main.orderFrontRegardless()
                panel.receivedClick = { [weak self, weak main, weak companion] valid in
                    guard let self, let main, let companion else { return }
                    guard valid, fixture.isIdleShell, controls?.didReceiveClick == false else {
                        controls?.record("unexpectedClick")
                        return
                    }
                    controls?.didReceiveClick = true
                    controls?.record("click")
                    main.contentView?.subviews.forEach { $0.removeFromSuperview() }
                    addEditor(to: main, id: "primary", companion: companion)
                }
            }
            if fixture.isIdleShell {
                controls?.mountDormantBar(in: main, companion: companion)
                return
            }
            if fixture == .controlsIdleWorking {
                let work = panel("cursor", frame: CGRect(x: screen.midX, y: screen.midY, width: 28, height: 40), level: 105)
                work.setAccessibilityChildren([])
            }
            addEditor(to: main, id: "primary", companion: companion)
            return
        }
        if fixture.isHandoff && fixture != .controlsHandoffNoAudio && !fixture.isConnecting {
            controls?.record("capturing")
        }
        if fixture.isFolded {
            addBackground(screen: screen)
            let main = panel("main", frame: CGRect(x: origin.x, y: screen.maxY - 162, width: 509, height: 157))
            let companion = emptyCompanion(screen: screen, origin: origin)
            if fixture != .controlsFoldedNoFocus { main.makeKeyAndOrderFront(nil) }
            controls?.mountFolded(in: main) { [weak self, weak main, weak companion] in
                guard let self, let main, let companion else { return }
                expansionCount += 1
                controls?.record("expand")
                guard expansionCount == 1 else { return }
                main.contentView?.subviews.forEach { $0.removeFromSuperview() }
                addEditor(to: main, id: "primary", companion: companion)
            }
            return
        }
        if fixture.isVoiceFirst {
            presentCollapsedVoice(screen: screen, origin: origin)
            return
        }
        if fixture.hasBackdrop || fixture.hasVoiceControls {
            presentBackdrop(screen: screen, origin: origin)
            return
        }
        let main = panel("main", frame: CGRect(origin: origin, size: CGSize(width: 509, height: 116)))
        addExpand(to: main)
        if fixture != .lateExpansion {
            let companion = panel("companion", frame: CGRect(
                x: origin.x + 115, y: screen.maxY - 169, width: 338, height: 169
            ))
            addExpand(to: companion)
            if fixture == .ambiguousEditors { addEditor(to: companion, id: "secondary") }
        }
        if fixture == .ambiguousEditors || fixture == .readOnlyEditor {
            addEditor(to: main, id: "primary")
        } else if fixture != .lateExpansion {
            mountEditor(in: main, after: fixture == .lateEditor ? 950 : 320)
        }
        main.orderFrontRegardless()
    }

    private func presentCollapsedVoice(screen: CGRect, origin: CGPoint) {
        if fixture.hasBackdrop { addBackground(screen: screen) }
        let main = panel("main", frame: CGRect(origin: origin, size: CGSize(width: 509, height: 116)))
        if [.voiceFirstDual, .voiceFirstBackdrop, .voiceFirstTransition, .voiceFirstDuplicate,
            .voiceFirstInteractive, .voiceFirstPreexisting, .voiceFirstHidden].contains(fixture) {
            let companion = emptyCompanion(screen: screen, origin: origin)
            companionPanel = companion
            if fixture == .voiceFirstDuplicate { addExpand(to: companion) }
            if fixture == .voiceFirstInteractive {
                let control = NSButton(title: "Settings", target: self, action: #selector(unexpectedControl))
                control.setAccessibilityLabel("Settings")
                control.frame = NSRect(x: 18, y: 24, width: 90, height: 24)
                companion.contentView?.addSubview(control)
            }
        }
        if fixture == .voiceFirstPreexisting {
            addEditor(to: main, id: "primary", companion: companionPanel)
            return
        }
        if fixture == .voiceFirstTransition {
            let transient = panel("transition", frame: CGRect(
                x: screen.midX, y: screen.midY, width: 212, height: 72
            ))
            transient.setAccessibilityChildren([])
            mountTask = Task { [weak self, weak transient] in
                do { try await Task.sleep(for: .milliseconds(380)) } catch { return }
                guard let self, let transient else { return }
                transient.orderOut(nil)
                windows.removeAll { $0 === transient }
                controls?.record("settled")
            }
        }
        addExpand(to: main)
        controls?.record("collapsed")
    }

    /// Test actual WindowServer transitions. The incident described a
    /// lifetime, not a known layer, so model both possible kinds separately.
    private func simulatePanelTransition(_ main: NSPanel, screen: CGRect) {
        switch fixture {
        case .controlsIdleVoicePulse, .controlsIdleVoiceThird, .controlsIdleVoiceBackdrop,
             .controlsIdleVoiceNoFocus, .controlsIdleVoiceWindowGap, .controlsIdleVoiceWindowSwap: break
        default: return
        }
        controls?.mustSettle = true
        mountTask = Task { [weak self, weak main] in
            do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
            guard let self, let main, let controls, main.isVisible, main.isKeyWindow else { return }
            let originalID = main.windowNumber
            switch fixture {
            case .controlsIdleVoiceBackdrop:
                controls.settledAt = .now
                addBackground(screen: screen)
                controls.record("backdrop")
            case .controlsIdleVoiceWindowSwap:
                let content = main.contentView
                main.contentView = nil
                main.orderOut(nil)
                let new = panel("main", frame: main.frame)
                new.contentView = content
                new.makeKeyAndOrderFront(nil)
                new.makeFirstResponder(nil)
                controls.record(new.windowNumber != originalID ? "windowChanged" : "windowFailure")
            case .controlsIdleVoiceNoFocus, .controlsIdleVoiceWindowGap:
                main.orderOut(nil)
                let noKey = fixture == .controlsIdleVoiceNoFocus
                if noKey { main.orderFrontRegardless() }
                guard !main.isKeyWindow, main.isVisible == noKey else {
                    controls.record("windowFailure")
                    return
                }
                controls.record(noKey ? "unkeyed" : "withdrawn")
                do { try await Task.sleep(for: .milliseconds(109)) } catch { return }
                controls.settledAt = .now
                main.makeKeyAndOrderFront(nil)
                main.makeFirstResponder(nil)
                controls.record(main.windowNumber == originalID && main.isKeyWindow ? "windowRestored" : "windowFailure")
            default:
                let layer = fixture == .controlsIdleVoicePulse ? 109 : 104
                let flash = panel("flash", frame: CGRect(x: screen.midX, y: screen.midY, width: 202, height: 66),
                                  level: layer)
                flash.ignoresMouseEvents = true
                flash.setAccessibilityChildren([])
                let number = CGWindowID(flash.windowNumber)
                for _ in 0..<12 where isOnScreen(number, layer: layer) != true {
                    do { try await Task.sleep(for: .milliseconds(5)) } catch { return }
                }
                guard !flash.isKeyWindow, main.isKeyWindow, isOnScreen(number, layer: layer) == true else {
                    controls.record("transientNotVisible")
                    return
                }
                controls.record(layer == 109 ? "auxiliary" : "thirdLauncher")
                let start = ContinuousClock.now
                do { try await Task.sleep(until: start + .milliseconds(109), clock: .continuous) } catch { return }
                controls.settledAt = .now
                controls.markPulse("orderOut")
                flash.orderOut(nil)
                windows.removeAll { $0 === flash }
                for _ in 0..<12 where isOnScreen(number, layer: layer) != false {
                    do { try await Task.sleep(for: .milliseconds(5)) } catch { return }
                }
                guard start.duration(to: .now) >= .milliseconds(109), isOnScreen(number, layer: layer) == false,
                      main.windowNumber == originalID, main.isVisible && main.isKeyWindow else {
                    controls.record("transientNotCleared")
                    return
                }
                controls.record("settled")
            }
        }
    }

    private func isOnScreen(_ number: CGWindowID, layer: Int) -> Bool? {
        guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return list.contains { info in
            (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == getpid() &&
            (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number &&
            (info[kCGWindowLayer as String] as? NSNumber)?.intValue == layer
        }
    }

    @objc private func unexpectedControl() {
        controls?.record("unexpectedControl")
    }

    /// Only the companion reports stale geometry. The primary AX window,
    /// editor and both real CG window numbers survive the entire interval.
    private func resizeComposer(_ editor: MockLauncherTextView, companion: Panel) {
        guard let controls, let window = editor.window, let scroll = editor.enclosingScrollView,
              scroll.frame.width == 158, window.firstResponder === editor, !editor.string.isEmpty else {
            controls?.record("badResizeOrigin")
            return
        }
        controls.transitionTask = Task { [weak self, weak controls, weak companion, weak editor, weak window] in
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            guard let self, let controls, let companion, let editor, let window, editor.window === window else { return }
            scroll.frame.size.width = 347
            let old = companion.accessibilityFrame()
            var larger = companion.frame
            larger.size.width += 44
            companion.setFrame(larger, display: true)
            companion.previousAXFrame = old
            controls.record("resize")
            if fixture == .controlsIdleVoiceUsageResizeStuck { return }
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            if fixture == .controlsIdleVoiceUsageResizeLostFocus {
                window.makeFirstResponder(nil)
                controls.record(window.firstResponder === window ? "lost" : "focusFailure")
            } else if fixture == .controlsIdleVoiceUsageResizeChanged {
                editor.string = "模拟输入框内容变更"
                controls.record("changed")
            }
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            companion.previousAXFrame = nil
            controls.record("aligned")
        }
    }

    private func emptyCompanion(screen: CGRect, origin: CGPoint) -> NSPanel {
        let width: CGFloat = fixture.isIdleComposer ? 397 : (fixture.isFolded ? 262 : 338)
        let companion = panel("companion", frame: CGRect(
            x: origin.x + 115, y: screen.maxY - 169, width: width, height: 169
        ))
        let group = NSView(frame: companion.contentView?.bounds ?? .zero)
        group.setAccessibilityElement(true)
        group.setAccessibilityRole(.group)
        companion.contentView?.addSubview(group)
        return companion
    }

    private func addBackground(screen: CGRect) {
        let bounds = fixture == .backdropPartial ? screen.insetBy(dx: 60, dy: 40) : screen
        let background = panel("background", frame: bounds, level: 102)
        if fixture == .backdropControls {
            let control = NSButton(title: "Stop", target: nil, action: nil)
            control.frame = NSRect(x: 24, y: 24, width: 84, height: 32)
            background.contentView?.addSubview(control)
            background.setAccessibilityChildren([control])
        } else {
            background.setAccessibilityChildren([])
        }
        if fixture == .backdropWorking {
            _ = panel("cursor", frame: CGRect(x: screen.midX, y: screen.midY, width: 28, height: 40), level: 105)
        }
    }

    private func addVoiceLayers(screen: CGRect) {
        // These are separate CG-visible windows. AXHidden describes
        // the overlays, not the editor or its two voice controls.
        let overlay = panel("overlay", frame: screen, level: 106, hiddenAX: true)
        let cursor = panel("cursor", frame: CGRect(
            x: screen.midX, y: screen.midY, width: 28, height: 40
        ), level: 105, hiddenAX: fixture != .controlsActiveLayer)
        overlay.setAccessibilityChildren([])
        cursor.setAccessibilityChildren([])
        if fixture == .controlsHiddenActivated { controls?.cursor = cursor }
    }

    private func presentBackdrop(screen: CGRect, origin: CGPoint) {
        if fixture.hasBackdrop && fixture != .backdropLate { addBackground(screen: screen) }
        mountTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self else { return }
            let main = panel("main", frame: CGRect(origin: origin, size: CGSize(width: 509, height: 116)))
            let single = fixture == .controlsLostFocus || fixture == .controlsTextSingle
            let companion = single ? nil : emptyCompanion(screen: screen, origin: origin)
            if fixture.hasVoiceLayers { addVoiceLayers(screen: screen) }
            if fixture == .backdropLate {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                addBackground(screen: screen)
            }
            do { try await Task.sleep(for: .milliseconds(420)) } catch { return }
            var frame = main.frame
            let height: CGFloat = fixture.isHandoff ? 116 : (fixture.isTextComposer ? 162 : (fixture.hasVoiceLayers ? 184 : 150))
            frame.origin.y = frame.maxY - height
            frame.size.height = height
            main.setFrame(frame, display: true)
            if fixture == .backdropAmbiguous, let companion { addEditor(to: companion, id: "secondary") }
            addEditor(to: main, id: "primary", companion: companion)
        }
    }

    func dismiss(keepingBackdrop: Bool = false) {
        mountTask?.cancel()
        mountTask = nil
        companionPanel = nil
        windows.removeAll { window in
            if keepingBackdrop && window.level.rawValue == 102 { return false }
            window.orderOut(nil)
            return true
        }
        fields.removeAll()
    }

    private func panel(_ id: String, frame: CGRect, level: Int = 104, hiddenAX: Bool = false) -> NSPanel {
        let window = Panel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.level = NSWindow.Level(rawValue: level)
        window.allowsKey = (fixture.hasVoiceControls || fixture == .lateExpansion)
            && fixture != .voiceFirstUnfocused && fixture != .controlsFoldedNoFocus
            && fixture != .controlsIdleNoKey && (!fixture.isThin || fixture.isIdleShell) && id == "main"
        window.setAccessibilityIdentifier("mock-voice-\(id)")
        if fixture.hasBackdrop || fixture.hasVoiceControls { window.setAccessibilitySubrole(.systemDialog) }
        window.isOpaque = false
        window.backgroundColor = level == 104 ? .windowBackgroundColor : .systemBlue.withAlphaComponent(0.05)
        window.ignoresMouseEvents = level != 104
        window.hasShadow = false
        if id == "flash" { controls?.markPulse("orderIn") }
        window.orderFrontRegardless()
        if level == 105 || level == 106 { window.setAccessibilityHidden(hiddenAX) }
        windows.append(window)
        return window
    }

    private func mountEditor(in main: NSPanel, after delay: Int) {
        mountTask = Task { [weak self, weak main] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, let main else { return }
            if fixture == .hiddenOverlays || fixture == .activeOverlays {
                let screen = main.screen?.frame ?? main.frame
                _ = panel("overlay", frame: screen, level: 106, hiddenAX: true)
                _ = panel("cursor", frame: CGRect(x: screen.midX, y: screen.midY, width: 28, height: 40),
                          level: 105, hiddenAX: fixture == .hiddenOverlays)
            }
            var frame = main.frame
            frame.origin.y = frame.maxY - 184
            frame.size.height = 184
            main.setFrame(frame, display: true)
            addEditor(to: main, id: "primary")
        }
    }

    private func addExpand(to window: NSPanel) {
        let label = fixture == .voiceFirstUnknown ? "Expand" : "Expand voice input"
        let button = NSButton(title: label, target: self, action: #selector(expand(_:)))
        button.setAccessibilityLabel(label)
        button.isEnabled = fixture != .voiceFirstDisabled
        button.frame = NSRect(x: 16, y: 72, width: 170, height: 30)
        window.contentView?.addSubview(button)
    }

    @objc private func expand(_ sender: NSButton) {
        expansionCount += 1
        controls?.record("expand")
        guard expansionCount == 1, let window = sender.window as? NSPanel else { return }
        if fixture == .lateExpansion {
            mountEditor(in: window, after: 800)
        } else if fixture.isVoiceFirst {
            sender.removeFromSuperview()
            if fixture == .voiceFirstHidden, let screen = window.screen {
                addVoiceLayers(screen: screen.frame)
            }
            let delay = fixture == .voiceFirstHidden ? 810 : 420
            mountTask = Task { [weak self, weak window] in
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, let window else { return }
                addEditor(to: window, id: "primary", companion: companionPanel)
            }
        }
    }

    private func addEditor(to window: NSPanel, id: String, companion: NSPanel? = nil) {
        let container = NSView(frame: NSRect(x: 12, y: 14, width: fixture.hasScroll ? 356 : 314, height: 38))
        let frame = fixture.isTextComposer
            ? NSRect(x: 14, y: 38, width: 401, height: 40)
            : NSRect(x: 4, y: 9, width: fixture.hasScroll ? 347 : 158, height: 20)
        let editor: MockLauncherTextView = switch fixture {
        case .controlsIdleLocked: MockFocusLockedTextView(frame: frame)
        case .controlsIdleVoiceReadGap: MockTransitionTextView(frame: frame)
        default: MockLauncherTextView(frame: frame)
        }
        if fixture.isIdleComposer { editor.frame = NSRect(x: 4, y: 9, width: 188, height: 20) }
        editor.isEditable = fixture != .readOnlyEditor
        editor.isSelectable = true
        editor.isRichText = false
        editor.isVerticallyResizable = false
        editor.setAccessibilityIdentifier("mock-voice-\(id)-editor")
        if fixture.hasBackdrop, controls == nil { editor.fixtureFocus = fixture != .backdropUnfocused && id == "primary" }
        if fixture == .readOnlyEditor { editor.string = "Read-only transcript" }
        if fixture == .voiceFirstDraft || fixture == .controlsHandoffDraft { editor.string = "已口述的内容，不能替换" }
        if fixture.hasScroll {
            let scroll = VoiceScrollView(frame: editor.frame)
            scroll.hasVerticalScroller = false
            scroll.hasHorizontalScroller = false
            scroll.borderType = .noBorder
            scroll.setAccessibilityIdentifier("mock-voice-scroll")
            if fixture == .controlsScrollWrongWindow {
                // AppKit otherwise propagates the container's AXWindow to its
                // document view. Only the container has the wrong owner here.
                editor.reportNativeOwner = true
                scroll.alternateWindow = companion
            }
            editor.frame.origin = .zero
            if fixture == .controlsScrollPress {
                scroll.onPress = { [weak self] in self?.controls?.record("unexpectedScrollPress") }
            }
            if fixture == .controlsScrollNested || fixture == .controlsScrollOtherEditor {
                let holder = NSView(frame: editor.frame)
                holder.addSubview(editor)
                if fixture == .controlsScrollNested {
                    holder.setAccessibilityElement(true)
                    holder.setAccessibilityRole(.group)
                } else {
                    let other = MockLauncherTextView(frame: NSRect(x: 0, y: 0, width: 142, height: 20))
                    other.setAccessibilityIdentifier("mock-voice-secondary-editor")
                    holder.addSubview(other)
                }
                scroll.documentView = holder
            } else {
                scroll.documentView = editor
            }
            container.addSubview(scroll)
        } else {
            container.addSubview(editor)
        }
        if let controls {
            editor.onFixtureEscape = onFixtureEscape
            window.contentView?.addSubview(container)
            controls.mount(editor: editor, main: window, companion: companion ?? window) { [weak self] text in
                guard let self else { return }
                let typing = fixture.isTextComposer || (fixture.isIdleComposer && self.controls?.voiceActive != true) || fixture == .controlsHandoffToText
                onSubmitCommand?(text, expansionCount == 1, typing ? .text : .voiceWithEditor)
            }
            return
        }
        let button = NSButton(title: "Send", target: self, action: #selector(submit(_:)))
        button.frame = NSRect(x: 180, y: 4, width: 76, height: 30)
        button.setAccessibilityLabel("Send this request to Skydive")
        button.isHidden = true
        editor.onEdit = { [weak button] text in button?.isHidden = text.isEmpty }
        fields[button] = editor
        container.addSubview(button)
        window.contentView?.addSubview(container)
        if fixture == .lateExpansion {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(editor)
        }
    }

    @objc private func submit(_ sender: NSButton) {
        guard let field = fields[sender] else { return }
        onSubmitCommand?(field.string, expansionCount == 1, .voiceWithEditor)
    }
}
