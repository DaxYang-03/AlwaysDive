import AppKit

extension MockVoiceControls {
    /// The notice first appears beside the composer while the connection
    /// is pending. Keep it mounted through Mute, focus, typing and Return.
    func showUsageNotice(voice: Leaf, editor: MockLauncherTextView, in window: NSPanel) {
        guard let composer = voice.superview, let root = composer.superview,
              let scroll = editor.enclosingScrollView, scroll.superview === composer,
              let companion = usageCompanion?.contentView, window.isKeyWindow,
              window.firstResponder === window else {
            record("invalidNoticeHost")
            return
        }
        scroll.frame.size.width = 158
        let host: NSView = switch fixture {
        case .controlsIdleVoiceUsageWrongGroup: composer
        case .controlsIdleVoiceUsageAuxiliary: companion
        default: root
        }
        let two = fixture == .controlsIdleVoiceUsageDuplicate || fixture == .controlsIdleVoiceUsageAndSlow
        for index in 0..<(two ? 2 : 1) {
            let outer = element(.group, frame: CGRect(x: 40 + index * 160, y: 6, width: 156, height: 28), in: host)
            let inner = element(.group, frame: outer.bounds, in: outer)
            let dismiss = element(.button, frame: CGRect(x: 2, y: 2, width: 24, height: 24), in: inner)
            let label: String = switch fixture {
            case .controlsIdleVoiceUsageUnknown: "Dismiss other notice"
            case .controlsIdleVoiceUsageAndSlow where index == 1: "Dismiss Slow connection"
            default: "Dismiss usage notice"
            }
            dismiss.setAccessibilityChildren([])
            dismiss.setAccessibilityEnabled(true)
            dismiss.setAccessibilityLabel(label)
            dismiss.setAccessibilityHelp(fixture == .controlsIdleVoiceUsageConflict ? "Continue" : label)
            dismiss.onPress = { [weak self] in self?.record("unexpectedDismiss") }
            let text = element(.staticText, frame: CGRect(x: 30, y: 7, width: 120, height: 14), in: inner)
            text.setAccessibilityChildren([])
            text.setAccessibilityValue("Fixture")
            if fixture == .controlsIdleVoiceUsageInteractive {
                text.onPress = { [weak self] in self?.record("unexpectedMessage") }
            }
            usageNotice = dismiss
        }
        guard let usageNotice else { return }
        record("usage")
        if fixture == .controlsIdleVoiceUsageAndSlow { record("slow") }
        switch fixture {
        case .controlsIdleVoiceUsageDefault:
            window.setAccessibilityDefaultButton(usageNotice)
        case .controlsIdleVoiceUsageContinue:
            let action = element(.button, frame: CGRect(x: 205, y: 8, width: 95, height: 24), in: root)
            action.setAccessibilityChildren([])
            action.setAccessibilityEnabled(true)
            action.setAccessibilityLabel("Continue")
            action.setAccessibilityHelp("Continue")
            action.onPress = { [weak self] in self?.record("unexpectedContinue") }
        case .controlsIdleVoiceUsageDraft:
            editor.string = "保留原有草稿 🌊"
            record("draftDuringConnect")
        case .controlsIdleVoiceUsageFocused:
            usageNotice.allowsFocus = true
            window.makeFirstResponder(usageNotice)
            record(window.firstResponder === usageNotice ? "taken" : "focusFailure")
        default: break
        }
    }
}
