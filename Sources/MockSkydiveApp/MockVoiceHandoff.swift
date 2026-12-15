import AppKit

/// Only the fixture reports a simulated input stream. No microphone is opened.
extension MockVoiceControls {
    private func control(_ label: String, in parent: NSView, frame: CGRect, help: String? = nil) -> Leaf {
        let node = element(.button, frame: frame, in: parent)
        node.setAccessibilityChildren([])
        node.setAccessibilityLabel(label)
        node.setAccessibilityHelp(help)
        node.setAccessibilityEnabled(true)
        node.onPress = { [weak self] in self?.record("unexpectedButton") }
        return node
    }

    private func rootGroup(in panel: NSPanel) -> Leaf? {
        guard let content = panel.contentView else { return nil }
        let empty = element(.group, frame: CGRect(x: 8, y: 4, width: 20, height: 20), in: content)
        empty.setAccessibilityChildren([])
        return element(.group, frame: content.bounds, in: content)
    }

    private func addDecorations(to parent: NSView) {
        for i in 0..<3 {
            let leaf = element(.unknown, frame: CGRect(x: 10 + i * 20, y: 8, width: 16, height: 16), in: parent)
            leaf.setAccessibilityChildren([])
        }
    }

    // The large circular shortcut and the rectangular button deliberately
    // share a label. Only the latter shares a parent with the voice stop.
    func mountFolded(in main: NSPanel, expand: @escaping () -> Void) {
        guard let root = rootGroup(in: main) else { return }
        let label = "Expand voice input"
        let circle = element(.group, frame: CGRect(x: 105, y: 50, width: 60, height: 60), in: root)
        let shortcutLabel = fixture == .controlsFoldedOtherLabel ? "Expand voice controls" : label
        let shortcutHelp = fixture == .controlsFoldedConflict ? "Send" : label
        let shortcut = control(shortcutLabel, in: circle, frame: CGRect(x: 2, y: 2, width: 55, height: 55),
                               help: fixture == .controlsFoldedNoHelp ? nil : shortcutHelp)
        shortcut.setAccessibilityIdentifier("mock-folded-shortcut")
        let wrapper = element(.group, frame: CGRect(x: 180, y: 48, width: 218, height: 68), in: root)
        let pair = element(.group, frame: wrapper.bounds, in: wrapper)
        let other = fixture == .controlsFoldedWrongGroup ? wrapper : pair
        let stopFrame = CGRect(x: 4, y: 10, width: 24, height: 24)
        if fixture != .controlsFoldedStaging {
            _ = control("Stop Skydive", in: other, frame: stopFrame)
        }
        let primary = mountPrimaryExpand(in: pair, expand: expand)
        switch fixture {
        case .controlsFoldedListening, .controlsFoldedActiveLeaf:
            let line = element(.group, frame: CGRect(x: 25, y: 56, width: 72, height: 24), in: root)
            let image = element(.image, frame: CGRect(x: 0, y: 3, width: 18, height: 18), in: line)
            image.setAccessibilityIdentifier("mock-listening-image")
            image.setAccessibilityChildren([])
            let text = element(.staticText, frame: CGRect(x: 19, y: 0, width: 53, height: 24), in: line)
            text.setAccessibilityIdentifier("mock-listening-hint")
            text.setAccessibilityChildren([])
            text.setAccessibilityValue("Listening")
            if fixture == .controlsFoldedActiveLeaf {
                text.onPress = { [weak self] in self?.record("unexpectedAction") }
            }
        case .controlsFoldedPairHint, .controlsFoldedCircleHint:
            let host = fixture == .controlsFoldedPairHint ? pair : circle
            let hint = element(.staticText, frame: CGRect(x: 4, y: 38, width: 50, height: 16), in: host)
            hint.setAccessibilityIdentifier("mock-listening-hint")
            hint.setAccessibilityChildren([])
            hint.setAccessibilityValue("Listening")
        case .controlsFoldedNotice, .controlsFoldedNoticeConflict:
            mountStatus(in: root, companion: main)
        case .controlsFoldedExtra:
            _ = control("Settings", in: root, frame: CGRect(x: 30, y: 24, width: 60, height: 24))
        default: break
        }
        addDecorations(to: root)
        record("collapsed")
        if fixture == .controlsFoldedStaging {
            Task { [weak self, weak pair] in
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                guard let self, let pair, pair.window != nil else { return }
                _ = control("Stop Skydive", in: pair, frame: stopFrame)
                record("paired")
            }
        } else if fixture == .controlsFoldedRecreated || fixture == .controlsFoldedAnimating {
            // Keep the same panel and semantic controls while the UI changes.
            // A successful expansion removes this hierarchy and ends the loop.
            let origin = main.frame.origin
            Task { [weak self, weak main, weak pair, weak primary] in
                guard let self, let main, let pair, var current = primary else { return }
                for step in 1...60 {
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                    guard main.isVisible, pair.window === main else { return }
                    if fixture == .controlsFoldedRecreated {
                        current.removeFromSuperview()
                        current = mountPrimaryExpand(in: pair, expand: expand)
                        if step == 1 { record("rebuilt") }
                    } else {
                        main.setFrameOrigin(CGPoint(x: origin.x, y: origin.y + (step.isMultiple(of: 2) ? 0 : 1)))
                        if step == 1 { record("drifted") }
                    }
                }
            }
        }
    }

    private func mountPrimaryExpand(in pair: NSView, expand: @escaping () -> Void) -> Leaf {
        let label = "Expand voice input"
        let button = control(label, in: pair, frame: CGRect(x: 48, y: 8, width: 88, height: 28),
                             help: fixture == .controlsFoldedNoHelp ? nil : label)
        button.setAccessibilityIdentifier("mock-folded-primary")
        button.onPress = { [weak self, weak button, weak pair] in
            guard let button, let pair, button.superview === pair,
                  let window = pair.window, window.isKeyWindow else {
                self?.record("staleExpand")
                return
            }
            expand()
        }
        return button
    }

    func mountHandoff(editor: MockLauncherTextView, main: NSPanel, companion: NSPanel) {
        guard let scroll = editor.enclosingScrollView, let root = rootGroup(in: main) else { return }
        let group = element(.group, frame: CGRect(x: 40, y: 36, width: 429, height: 36), in: root)
        let hint = element(.staticText, frame: CGRect(x: 12, y: 8, width: 120, height: 20), in: group)
        hint.setAccessibilityChildren([])
        hint.setAccessibilityValue("Fixture")
        placeholder = hint
        scroll.removeFromSuperview()
        scroll.frame = CGRect(x: 12, y: 8, width: 347, height: 20)
        group.addSubview(scroll)
        let notice = fixture == .controlsHandoffNotice || fixture == .controlsHandoffNoticeConflict
        let connecting = fixture.isConnecting || fixture == .controlsHandoffConnecting
        let becameText = fixture == .controlsHandoffToText
        let label = becameText ? "Speak to Skydive" : (connecting ? "Cancel voice connection" : "Mute microphone")
        let unknown = fixture == .controlsConnectingUnknown || fixture == .controlsHandoffUnknown
        let first = unknown ? "Cancel voice transfer" : label
        let help = fixture == .controlsConnectingConflict ? "Send" : first
        _ = control(first, in: group, frame: CGRect(x: 369, y: 6, width: 24, height: 24), help: help)
        let other: NSView
        switch fixture {
        case .controlsHandoffWrongGroup, .controlsConnectingWrongGroup: other = root
        case .controlsHandoffWrongWindow: other = companion.contentView ?? root
        default: other = group
        }
        let stopFrame = becameText ? CGRect(x: 376.8, y: 13.8, width: 8.4, height: 8.4)
                                   : CGRect(x: 399, y: 6, width: 24, height: 24)
        _ = control("Stop Skydive", in: other, frame: stopFrame,
                    help: fixture == .controlsHandoffConflict ? "Send" : nil)
        if fixture == .controlsHandoffExtra {
            _ = control("Settings", in: root, frame: CGRect(x: 260, y: 10, width: 60, height: 24))
        }
        addDecorations(to: root)
        if notice { mountStatus(in: root, companion: companion) }

        // Mute, Cancel and Stop retain control()'s unexpectedButton action.
        // Only this fixture ends its own stream as the text bar appears.
        if becameText { record("becameText") }
    }

    /// Mutate the original field synchronously at the first AX text edit.
    /// Nothing here changes the production focus, audio or delivery checks.
    func interruptVoiceEdit(_ editor: MockLauncherTextView, in main: NSPanel) {
        switch fixture {
        case .controlsHandoffLostFocus:
            main.makeFirstResponder(nil)
            record(main.firstResponder === editor ? "focusFailure" : "lost")
        case .controlsHandoffReplacement:
            guard let scroll = editor.enclosingScrollView else { record("noScroll"); return }
            let replacement = MockLauncherTextView(frame: editor.frame)
            replacement.setAccessibilityIdentifier("mock-voice-primary-editor")
            replacement.onEdit = { [weak self] _ in self?.record("unexpectedEdit") }
            scroll.documentView = replacement
            main.makeFirstResponder(replacement)
            record("replaced")
        case .controlsHandoffChangedDraft:
            editor.string = "已口述的内容，不能替换"
            record("draft")
        case .controlsHandoffCleared:
            editor.string = ""
            record("cleared")
        case .controlsHandoffContended:
            record("otherInput")
        default: break
        }
    }
}
