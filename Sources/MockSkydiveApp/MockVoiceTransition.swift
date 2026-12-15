import AppKit

/// Simulate a brief missing AXValue and character count during a view update.
/// This does not mutate the text storage or the native first responder.
@MainActor
final class MockTransitionTextView: MockLauncherTextView {
    var unavailable = false
    var onMissingRead: (() -> Void)?

    override func accessibilityValue() -> String? {
        if unavailable {
            onMissingRead?()
            onMissingRead = nil
            return nil
        }
        return super.accessibilityValue()
    }

    @available(macOS, deprecated: 10.10)
    override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        if Thread.isMainThread && [kAXValueAttribute, kAXNumberOfCharactersAttribute].contains(attribute.rawValue) {
            let missing = MainActor.assumeIsolated {
                guard unavailable else { return false }
                onMissingRead?()
                onMissingRead = nil
                return true
            }
            if missing { return nil }
        }
        return super.accessibilityAttributeValue(attribute)
    }
}

extension MockVoiceControls {
    /// Start in the observed Mute shape before changing it. A responder or
    /// write request during a transition is recorded, never queued for later.
    func simulateEditorTransition(voice: Leaf, stop: Leaf, editor: MockLauncherTextView, window: NSPanel) {
        switch fixture {
        case .controlsIdleVoiceReplacement:
            guard let scroll = editor.enclosingScrollView else { return }
            replaceVoiceField(editor, in: scroll, voice: voice, window: window)
            return
        case .controlsIdleVoiceRemount, .controlsIdleVoiceReadGap, .controlsIdleVoiceTree,
             .controlsIdleVoiceFocusedSwap, .controlsIdleVoiceDraftSwap, .controlsIdleVoiceTakeover,
             .controlsIdleVoiceConflict, .controlsIdleVoiceDual: break
        default: return
        }
        mustSettle = true
        transitionTask = Task { [weak self, weak voice, weak stop, weak window, weak editor] in
            do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
            guard let self, let window, let voice, let stop, let editor, let scroll = editor.enclosingScrollView,
                  let bar = scroll.superview, voice.superview === bar, stop.superview === bar else { return }
            switch fixture {
            case .controlsIdleVoiceConflict:
                let extra = element(.button, frame: CGRect(x: 280, y: 4, width: 44, height: 22), in: bar)
                extra.setAccessibilityLabel("Resume")
                extra.setAccessibilityHelp("Resume")
                extra.setAccessibilityEnabled(true)
                extra.setAccessibilityChildren([])
                extra.onPress = { [weak self] in self?.record("unexpectedButton") }
                record("conflict")
                return
            case .controlsIdleVoiceTakeover:
                voice.allowsFocus = true
                window.makeFirstResponder(voice)
                record(window.firstResponder === voice ? "taken" : "focusFailure")
                return
            case .controlsIdleVoiceDual:
                let second = MockLauncherTextView(frame: CGRect(x: 221, y: 8, width: 110, height: 20))
                second.setAccessibilityIdentifier("mock-voice-secondary-editor")
                second.onEdit = { [weak self] _ in self?.record("unexpectedEdit") }
                second.onFocusRequest = { [weak self] in self?.record("unexpectedFocus") }
                bar.addSubview(second)
                record("ambiguous")
                return
            case .controlsIdleVoiceFocusedSwap:
                guard window.firstResponder === editor else { record("focusFailure"); return }
                window.makeFirstResponder(nil)
                replaceVoiceField(editor, in: scroll, voice: voice, window: window)
                return
            case .controlsIdleVoiceReadGap:
                guard let field = editor as? MockTransitionTextView else { return }
                field.onMissingRead = { [weak self] in self?.record("readWhileMissing") }
                field.unavailable = true
                record("unreadable")
            case .controlsIdleVoiceTree:
                voice.removeFromSuperview()
                stop.removeFromSuperview()
                record("controlsMissing")
            default:
                scroll.documentView = nil
                scroll.removeFromSuperview()
                record("detached")
            }
            do { try await Task.sleep(for: .milliseconds(109)) } catch { return }
            settledAt = .now
            switch fixture {
            case .controlsIdleVoiceReadGap:
                (editor as? MockTransitionTextView)?.unavailable = false
                record("readable")
            case .controlsIdleVoiceTree:
                for (previous, label) in [(voice, "Mute microphone"), (stop, "Stop Skydive")] {
                    let new = element(.button, frame: previous.frame, in: bar)
                    new.setAccessibilityChildren([])
                    new.setAccessibilityLabel(label)
                    new.setAccessibilityHelp(label)
                    new.setAccessibilityEnabled(true)
                    new.onPress = { [weak self] in self?.record("unexpectedButton") }
                }
                record("controlsRestored")
            default:
                bar.addSubview(scroll)
                replaceVoiceField(editor, in: scroll, voice: voice, window: window)
            }
        }
    }

    private func replaceVoiceField(
        _ original: MockLauncherTextView, in scroll: NSScrollView, voice: Leaf, window: NSPanel
    ) {
        let other = MockLauncherTextView(frame: original.frame)
        other.isEditable = true
        other.isSelectable = true
        other.isRichText = false
        other.isVerticallyResizable = false
        other.setAccessibilityIdentifier("mock-voice-primary-editor")
        other.setAccessibilityPlaceholderValue("Control computer")
        if fixture == .controlsIdleVoiceDraftSwap { other.string = "保留原有草稿 🌊" }
        mustSettle = true
        settledAt = .now
        scroll.documentView = other
        replaceEditor(with: other)
        bindIdleEditor(other, in: window, voice: voice)
        guard original.window == nil, other.window === window, window.firstResponder !== other else {
            record("replacementFailure")
            return
        }
        record(fixture == .controlsIdleVoiceDraftSwap ? "draftReplacement" : "replaced")
    }
}
