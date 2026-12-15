import AppKit

/// Model a connection in the same launcher. Only an actual AXPress on the
/// designated button may initiate it. No audio engine or network is involved.
extension MockVoiceControls {
    func configureVoiceSwitch(voice: Leaf, stop: Leaf, editor: MockLauncherTextView, window: NSPanel) {
        if voiceExpanded {
            didConnect(voice: voice, stop: stop, editor: editor, window: window)
            return
        }
        if fixture == .controlsIdleLaunchConnecting {
            connect(voice: voice, stop: stop, editor: editor, window: window)
            return
        }
        voice.onPress = { [weak self, weak voice, weak stop, weak editor, weak window] in
            guard let self, let voice, let stop, let editor, let window else { return }
            guard voice.window === window, stop.window === window, editor.window === window,
                  editor.string.isEmpty, !voiceActive else {
                record("invalidVoiceAction")
                return
            }
            record(fixture.startsMuted ? "unmute" : "speak")
            voice.onPress = { [weak self] in self?.record("unexpectedButton") }
            switch fixture {
            case .controlsIdleVoiceFolded: foldVoice?()
            case .controlsIdleVoiceNoChange: break
            case .controlsIdleVoiceRetry:
                label(voice, "Retry")
                record("retry")
            case _ where fixture.hasUsageNotice || fixture == .controlsIdleVoiceConnecting ||
                fixture == .controlsIdleVoiceTimeout:
                connect(voice: voice, stop: stop, editor: editor, window: window)
            default:
                didConnect(voice: voice, stop: stop, editor: editor, window: window)
            }
        }
    }

    private func label(_ voice: Leaf, _ title: String) {
        voice.setAccessibilityLabel(title)
        voice.setAccessibilityHelp(title)
    }

    private func connect(voice: Leaf, stop: Leaf, editor: MockLauncherTextView, window: NSPanel) {
        label(voice, "Cancel voice connection")
        record("connecting")
        if fixture.hasUsageNotice {
            showUsageNotice(voice: voice, editor: editor, in: window)
        }
        // Hold the same editor and button indefinitely. The bridge owns the
        // timeout and must not try to cancel, type, or retry the request.
        if fixture == .controlsIdleVoiceTimeout { return }
        Task { [weak self, weak voice, weak stop, weak editor, weak window] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, let voice, let stop, let editor, let window, window.isVisible else { return }
            didConnect(voice: voice, stop: stop, editor: editor, window: window)
        }
    }

    private func didConnect(voice: Leaf, stop: Leaf, editor: MockLauncherTextView, window: NSPanel) {
        hideHolder?.removeFromSuperview()
        label(voice, "Mute microphone")
        stop.frame = voice.frame
        voice.frame.origin.x -= 28
        voiceActive = true
        record("mute")
        if fixture != .controlsIdleVoiceNoStream { record("capturing") }
        voicePresented?()
        simulateEditorTransition(voice: voice, stop: stop, editor: editor, window: window)
    }
}
