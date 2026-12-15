import AppKit

/// The observed text and voice composers have controls that must never be pressed.
/// Only an actual Return received by the text view can drive the key path.
@MainActor
final class MockVoiceControls {
    final class Leaf: NSView {
        var onPress: (() -> Void)?
        var allowsFocus = false
        override var acceptsFirstResponder: Bool { allowsFocus }

        override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
            let name = NSStringFromSelector(selector)
            if name.hasPrefix("accessibilityPerform") {
                return name == "accessibilityPerformPress" && onPress != nil
            }
            return super.isAccessibilitySelectorAllowed(selector)
        }

        override func accessibilityPerformPress() -> Bool {
            guard let onPress else { return false }
            onPress()
            return true
        }
    }

    let fixture: MockPanelFixture
    weak var placeholder: NSView?
    private let actions: MockEventLogger
    private(set) weak var editor: MockLauncherTextView?
    private var submit: ((String) -> Void)?
    private var keyMonitor: Any?
    private var focusChange: Task<Void, Never>?
    private weak var pendingNotice: Leaf?
    weak var usageNotice: Leaf?
    weak var usageCompanion: NSPanel?
    var startCompanionAnimation: ((MockLauncherTextView) -> Void)?
    var voiceActive = false
    weak var hideHolder: NSView?
    var voicePresented: (() -> Void)?
    var foldVoice: (() -> Void)?
    var voiceExpanded = false
    var transitionTask: Task<Void, Never>?
    var mustSettle = false
    var settledAt: ContinuousClock.Instant?
    var didReceiveClick = false
    weak var cursor: NSPanel?

    init(fixture: MockPanelFixture, log: URL) {
        self.fixture = fixture
        actions = MockEventLogger(fileURL: log.appendingPathExtension("actions"))
    }

    func replaceEditor(with replacement: MockLauncherTextView) {
        replacement.onFixtureReturn = { [weak self] event in self?.receiveReturn(event) }
        replacement.onFixtureEscape = editor?.onFixtureEscape
        editor = replacement
    }

    /// No input operation may start during a switch. The fixture never delays
    /// an event for the application; an early focus or edit fails the trace.
    func checkTransitionTiming() {
        if mustSettle && settledAt.map({ $0.duration(to: .now) >= .milliseconds(100) }) != true {
            record("prematureInput")
        }
    }

    func mount(editor: MockLauncherTextView, main: NSPanel, companion: NSPanel, submit: @escaping (String) -> Void) {
        self.editor = editor
        self.submit = submit
        // Observe delivery to this mock even if the responder has changed.
        // Never consume or forward events. Only the text view can submit.
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 36 || event.keyCode == 76 { self?.record("dispatch") }
                return event
            }
        }
        let send = "Send this request to Skydive"
        if fixture.isIdleComposer {
            if fixture.hasUsageNotice { usageCompanion = companion }
            editor.onFixtureReturn = { [weak self] event in self?.receiveReturn(event) }
            mountIdleComposer(editor: editor, in: main)
            return
        } else if fixture.isHandoff {
            mountHandoff(editor: editor, main: main, companion: companion)
        } else if fixture.isTextComposer {
            mountTextComposer(main, companion: companion, editor: editor)
        } else {
            let muteLabel = fixture == .controlsChinese ? "静音麦克风" : "Mute microphone"
            let stopLabel = fixture == .controlsChinese ? "停止 Skydive" : "Stop Skydive"
            let mute = add(muteLabel, in: main, x: fixture.hasScroll ? 390 : 336)
            mute.setAccessibilityHelp(fixture == .controlsConflict ? send : muteLabel)
            if fixture != .controlsMissing {
                let unknown = fixture == .controlsUnknown || fixture == .controlsHiddenUnknown
                let stop = add(unknown ? "Close" : stopLabel, in: main, x: fixture.hasScroll ? 422 : 368)
                if fixture.hasSlowNotice {
                    mountSlowNotice(main, companion: companion, editor: editor, buttons: [mute, stop])
                }
            }
        }
        switch fixture {
        case .controlsPassiveLeaves, .controlsActiveLeaf, .controlsHiddenLayers, .controlsHiddenUnconfirmed,
             .controlsHiddenUnknown, .controlsActiveLayer, .controlsHiddenMixed, .controlsHiddenActivated,
             .voiceFirstHidden:
            let group = NSView(frame: CGRect(x: 50, y: 64, width: 88, height: 24))
            group.setAccessibilityElement(true)
            group.setAccessibilityRole(.group)
            main.contentView?.addSubview(group)
            for index in 0..<3 {
                let leaf = Leaf(frame: CGRect(x: 28 * index, y: 0, width: 24, height: 24))
                leaf.setAccessibilityElement(true)
                leaf.setAccessibilityRole(.unknown)
                leaf.setAccessibilityIdentifier("mock-leaf-\(index)")
                leaf.setAccessibilityChildren([])
                if fixture == .controlsActiveLeaf && index == 0 {
                    leaf.onPress = { [weak self] in self?.record("unexpectedLeaf") }
                }
                group.addSubview(leaf)
            }
        case .controlsExtra:
            _ = add("Send", in: main, x: 400)
        case .controlsAuxiliaryAction:
            let group = Leaf(frame: CGRect(x: 52, y: 34, width: 28, height: 28))
            group.setAccessibilityElement(true)
            group.setAccessibilityRole(.group)
            group.setAccessibilityIdentifier("mock-auxiliary-action")
            group.setAccessibilityChildren([])
            group.onPress = { [weak self] in self?.record("unexpectedGroup") }
            companion.contentView?.addSubview(group)
        case .controlsDisabledSend:
            add(send, in: main, x: 400).isEnabled = false
        case .controlsOtherSend:
            _ = add(send, in: companion, x: 208)
        case .controlsDuplicateSend:
            _ = add(send, in: main, x: 400)
            _ = add(send, in: main, x: 432)
        case .controlsDirectSend, .controlsUnconfirmed:
            let button = add(send, in: main, x: 400)
            button.action = #selector(pressSend(_:))
        default: break
        }
        editor.onFixtureReturn = { [weak self] event in self?.receiveReturn(event) }
        editor.onEdit = { [weak self, weak main, weak editor] text in
            guard let self, !text.isEmpty else { return }
            if fixture.isHandoff { placeholder?.removeFromSuperview() }
            record("edited")
            if fixture.isHandoff, let main, let editor { interruptVoiceEdit(editor, in: main) }
            if let pendingNotice {
                Task { [weak self, weak pendingNotice] in
                    try? await Task.sleep(for: .milliseconds(890))
                    pendingNotice?.setAccessibilityLabel("Dismiss Slow connection")
                    pendingNotice?.setAccessibilityHelp("Dismiss Slow connection")
                    self?.record("noticeReady")
                }
            }
            if fixture == .controlsUnfocused { main?.makeFirstResponder(nil) }
            if (fixture.changesFocus || fixture == .controlsAXGap), let main {
                interruptFocus(in: main)
            }
            if fixture == .controlsHiddenActivated {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(65))
                    self?.cursor?.setAccessibilityHidden(false)
                    self?.record("activated")
                }
            }
        }
        if fixture == .voiceFirstUnfocused {
            record("unfocused")
            return
        }
        main.makeKeyAndOrderFront(nil)
        if fixture.hasRestingVoiceWindow {
            main.makeFirstResponder(nil)
            editor.onFocusRequest = { [weak self, weak main, weak editor] in
                guard let self, let main, let editor else { return }
                record(main.firstResponder === editor ? "focused" : "focusFailure")
            }
            record(main.isKeyWindow && main.firstResponder === main ? "resting" : "focusFailure")
            return
        }
        let ready = main.makeFirstResponder(editor) && main.firstResponder === editor && main.isKeyWindow
        record(ready ? "ready" : "focusFailure")
    }

    func element(_ role: NSAccessibility.Role, frame: CGRect, in parent: NSView) -> Leaf {
        let node = Leaf(frame: frame)
        node.setAccessibilityElement(true)
        node.setAccessibilityRole(role)
        parent.addSubview(node)
        return node
    }

    // The text launcher exposes concentric Stop and Speak buttons alongside
    // the scroll area. Neither the order nor the overlap makes one a Send.
    private func mountTextComposer(_ main: NSPanel, companion: NSPanel, editor: MockLauncherTextView) {
        guard let content = main.contentView, let scroll = editor.enclosingScrollView else { return }
        let root = element(.group, frame: content.bounds, in: content)
        let composer = element(.group, frame: CGRect(x: 40, y: 48, width: 429, height: 82), in: root)
        scroll.removeFromSuperview()
        composer.addSubview(scroll)
        for index in 0..<3 {
            let item = element(.unknown, frame: CGRect(x: 18 + index * 20, y: 135, width: 14, height: 14), in: root)
            item.setAccessibilityChildren([])
        }
        let sibling = element(.group, frame: composer.frame, in: content)
        _ = element(.group, frame: CGRect(x: 0, y: 0, width: 16, height: 16), in: content)
        func control(_ title: String, edge: CGFloat, help: String? = nil, parent: NSView) {
            let frame = CGRect(x: 400 - edge / 2, y: 18 - edge / 2, width: edge, height: edge)
            let button = element(.button, frame: frame, in: parent)
            button.setAccessibilityChildren([])
            button.setAccessibilityLabel(title)
            button.setAccessibilityHelp(help)
            button.setAccessibilityEnabled(true)
            button.onPress = { [weak self] in self?.record("unexpectedButton") }
        }
        let chinese = fixture == .controlsTextChinese
        let speak = fixture == .controlsTextUnmute ? "Unmute microphone" : (chinese ? "与 Skydive 交谈" : "Speak to Skydive")
        let help = fixture == .controlsTextConflict ? "Send this request to Skydive" : speak
        control(chinese ? "停止 Skydive" : "Stop Skydive", edge: 8.4, parent: composer)
        control(speak, edge: 24, help: help, parent: fixture == .controlsTextWrongGroup ? sibling : composer)
        if fixture == .controlsTextExtra { control("Mute microphone", edge: 24, parent: composer) }
        if fixture.hasSlowNotice { mountStatus(in: root, companion: companion) }
    }

    // Keep the status message in its own sibling branch, outside the voice
    // editor. Tests may inspect roles and actions, never the status contents.
    private func mountSlowNotice(
        _ main: NSPanel, companion: NSPanel, editor: MockLauncherTextView, buttons: [NSButton]
    ) {
        let hostEditor: NSView = editor.enclosingScrollView ?? editor
        guard let content = main.contentView, let container = hostEditor.superview else { return }
        let root = element(.group, frame: content.bounds, in: content)
        let composer = element(.group, frame: CGRect(x: 0, y: 48, width: 509, height: 90), in: root)
        composer.addSubview(container)
        for button in buttons { composer.addSubview(button) }
        for i in 0..<2 {
            let leaf = element(.unknown, frame: CGRect(x: 420 + i * 24, y: 70, width: 20, height: 20), in: root)
            leaf.setAccessibilityChildren([])
        }
        mountStatus(in: root, companion: companion)
    }

    func mountStatus(in root: NSView, companion: NSPanel) {
        let host = fixture == .controlsSlowAuxiliary ? (companion.contentView ?? root) : root
        for i in 0..<(fixture == .controlsSlowDuplicate ? 2 : 1) {
            let outer = element(.group, frame: CGRect(x: CGFloat(16 + 134 * i), y: 12, width: 124.5, height: 28), in: host)
            let inner = element(.group, frame: CGRect(x: 0, y: 0, width: 124.58, height: 27.92), in: outer)
            let button = element(.button, frame: CGRect(x: 2, y: 2, width: 24, height: 24), in: inner)
            button.setAccessibilityChildren([])
            button.setAccessibilityEnabled(true)
            button.onPress = { [weak self] in self?.record("unexpectedNotice") }
            let label: String = switch fixture {
            case .controlsSlowChinese: "关闭连接缓慢提示"
            case .controlsSlowUnknown: "Dismiss warning"
            case .controlsSlowLate: "Pending"
            default: "Dismiss Slow connection"
            }
            button.setAccessibilityLabel(label)
            let conflictingHelp = fixture == .controlsSlowConflict || fixture == .controlsHandoffNoticeConflict ||
                fixture == .controlsFoldedNoticeConflict
            button.setAccessibilityHelp(conflictingHelp ? "Send this request to Skydive" : label)
            if fixture == .controlsSlowLate { pendingNotice = button }
            if fixture != .controlsSlowUnpaired {
                let message = element(.staticText, frame: CGRect(x: 30, y: 7, width: 88.5, height: 14), in: inner)
                message.setAccessibilityChildren([])
                message.setAccessibilityValue("Fixture")
                if fixture == .controlsSlowInteractive {
                    message.onPress = { [weak self] in self?.record("unexpectedMessage") }
                }
            }
        }
    }

    // Simulate one unavailable ownership attribute separately from a real
    // first-responder transfer. Both restore the same AX element afterwards.
    private func interruptFocus(in main: NSPanel) {
        guard focusChange == nil else { return }
        let immediate = fixture == .controlsInitialLoss
        if immediate {
            main.makeFirstResponder(nil)
            record(main.firstResponder !== editor ? "lost" : "focusFailure")
        }
        focusChange = Task { [weak self, weak main] in
            if !immediate { try? await Task.sleep(for: .milliseconds(65)) }
            guard let self, let main, let editor else { return }
            if fixture == .controlsAXGap {
                editor.omitFixtureOwner = true
                record(main.firstResponder === editor ? "gap" : "focusFailure")
            } else if !immediate {
                main.makeFirstResponder(nil)
                record(main.firstResponder !== editor ? "lost" : "focusFailure")
            }
            try? await Task.sleep(for: .milliseconds(190))
            editor.omitFixtureOwner = false
            if fixture.changesFocus { main.makeFirstResponder(editor) }
            record(main.firstResponder === editor ? "restored" : "focusFailure")
        }
    }

    private func add(_ label: String, in window: NSPanel, x: CGFloat) -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(unexpectedPress(_:)))
        button.isBordered = false
        // AppKit adds a one-point border on each side in the AX hit frame.
        let edge: CGFloat = fixture == .controlsScaled ? 30 : 22
        button.frame = CGRect(x: x, y: 20, width: edge, height: edge)
        button.setAccessibilityLabel(label)
        window.contentView?.addSubview(button)
        return button
    }

    @objc private func unexpectedPress(_ sender: NSButton) {
        record("unexpectedButton")
    }

    @objc private func pressSend(_ sender: NSButton) {
        record("send")
        if fixture == .controlsUnconfirmed { sender.isHidden = true }
        if let editor { submit?(editor.string) }
    }

    private func receiveReturn(_ event: NSEvent) {
        guard let editor, let window = editor.window, window === event.window, window.isKeyWindow,
              window.firstResponder === editor, event.type == .keyDown, event.keyCode == 36, !event.isARepeat,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else {
            record("invalidKey")
            return
        }
        guard event.cgEvent?.getIntegerValueField(.eventTargetUnixProcessID) == Int64(getpid()) else {
            record("wrongTarget")
            return
        }
        if fixture.hasUsageNotice && usageNotice?.window !== window { record("noticeMissing") }
        checkForeground()
        record("return")
        submit?(editor.string)
        if fixture == .controlsIdleTwice || (fixture.isIdleVoice && fixture != .controlsIdleVoiceUnconfirmed) {
            editor.string = ""
            if fixture == .controlsIdleTwice { window.makeFirstResponder(nil) }
            record("cleared")
        }
    }

    func checkForeground() {
        if fixture.resizesAfterWrite || fixture == .controlsIdleVoiceUsageAndSlow {
            if !NSApp.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() {
                record("wrongForeground")
            }
        }
    }

    func record(_ action: String) {
        markPulse(action)
        do { try actions.append(action) }
        catch { fputs("Cannot record mock control event\n", stderr); exit(3) }
    }

    /// Monotonic ticks can be compared with the caller's error timestamp
    /// without relying on which process flushes its log first.
    func markPulse(_ event: String) {
        guard fixture == .controlsIdleVoicePulse || fixture.resizesAfterWrite else { return }
        let stamp = DispatchTime.now().uptimeNanoseconds
        let timeline = MockEventLogger(fileURL: actions.fileURL.appendingPathExtension("timing"))
        do { try timeline.append([event: stamp]) }
        catch { fputs("Cannot record mock window timing\n", stderr); exit(3) }
    }
}
