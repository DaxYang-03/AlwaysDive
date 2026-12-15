import AppKit
import Foundation

@MainActor
final class MockSkydiveAppDelegate: NSObject, NSApplicationDelegate {
    private enum State {
        case closed
        case visible
        case working
    }

    private let config: MockSkydiveConfig
    private let logger: MockEventLogger
    private let launcherPanel: MockLauncherPanel
    private let voiceFixture: MockVoicePanels?
    private var escapeMonitor: Any?
    private let workingOverlay: MockWorkingOverlayPanel
    private var hotKeyManager: CarbonHotKeyManager?
    private var workCompletionTask: Task<Void, Never>?
    private var state: State = .closed

    init(config: MockSkydiveConfig) {
        self.config = config
        self.logger = MockEventLogger(fileURL: config.logFileURL)
        self.launcherPanel = MockLauncherPanel(initialMode: config.startMode)
        self.voiceFixture = config.fixture.map { MockVoicePanels(fixture: $0, log: config.logFileURL) }
        self.workingOverlay = MockWorkingOverlayPanel()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        installMainMenu()
        wirePanelCallbacks()
        if config.fixture?.isIdleVoice == true {
            // A state transition may never be implemented as close + reopen.
            voiceFixture?.onFixtureEscape = { [weak self] _ in self?.recordTransition("unexpectedEscape") }
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 { self?.recordTransition("escapeDispatch") }
                return event
            }
        }

        // Keep both windows pre-created and hidden, matching real Skydive's CGWindowList shape.
        launcherPanel.orderOut(nil)
        workingOverlay.orderOut(nil)

        let manager = CarbonHotKeyManager { [weak self] action in
            self?.handleHotKey(action)
        }
        manager.install(wakeHotKey: config.wakeHotKey)
        hotKeyManager = manager

        if config.showOnLaunch {
            openLauncher()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        workCompletionTask?.cancel()
        hotKeyManager?.uninstall()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if config.fixture?.isIdleVoice == true {
            if config.fixture?.isIdleLaunch == true, state == .closed {
                recordTransition("opened")
                openLauncher()
            } else {
                recordTransition("unexpectedReopen")
            }
            return false
        }
        if state == .visible { voiceFixture?.observeReopen() }
        if state == .closed {
            openLauncher()
        }
        return false
    }

    private func recordTransition(_ marker: String) {
        let recorder = MockEventLogger(fileURL: config.logFileURL.appendingPathExtension("actions"))
        do { try recorder.append(marker) }
        catch { exit(3) }
    }

    @objc private func toggleComposerMenuAction(_ sender: Any?) {
        toggleLauncher()
    }

    @objc private func stopSessionMenuAction(_ sender: Any?) {
        stopWorking()
    }

    private func wirePanelCallbacks() {
        launcherPanel.onSubmitCommand = { [weak self] rawText, switchedFromVoice, mode in
            self?.handleSubmission(rawText: rawText, switchedFromVoice: switchedFromVoice, mode: mode)
        }
        voiceFixture?.onSubmitCommand = launcherPanel.onSubmitCommand
        launcherPanel.onDismiss = { [weak self] in
            self?.closeLauncher()
        }
        launcherPanel.onStopRequested = { [weak self] in
            self?.stopWorking()
        }
    }

    private func handleHotKey(_ action: CarbonHotKeyManager.HotKeyAction) {
        if config.fixture?.isIdleVoice == true {
            recordTransition("unexpectedShortcut")
            return
        }
        switch action {
        case .toggleLauncher:
            toggleLauncher()
        case .stopWorking:
            stopWorking()
        }
    }

    private func toggleLauncher() {
        switch state {
        case .closed:
            openLauncher()
        case .visible:
            closeLauncher()
        case .working:
            stopWorking()
            openLauncher()
        }
    }

    private func openLauncher() {
        workCompletionTask?.cancel()
        workingOverlay.hide()
        state = .visible
        if let voiceFixture {
            voiceFixture.present()
        } else {
            launcherPanel.present(mode: config.startMode)
        }
    }

    private func closeLauncher() {
        voiceFixture?.dismiss()
        launcherPanel.dismiss()
        if state == .visible {
            state = .closed
        }
    }

    private func stopWorking() {
        workCompletionTask?.cancel()
        workCompletionTask = nil
        workingOverlay.hide()
        voiceFixture?.dismiss()
        launcherPanel.dismiss()
        state = .closed
    }

    private func handleSubmission(rawText: String, switchedFromVoice: Bool, mode: MockLauncherMode) {
        switch MockSkydiveConfig.validateSubmission(rawText) {
        case .failure(let error):
            launcherPanel.showValidationError(error.localizedDescription)
        case .success(let validated):
            do {
                try logger.recordSubmission(
                    text: validated,
                    switchedFromVoice: switchedFromVoice,
                    mode: mode,
                    expansionCount: voiceFixture?.expansionCount
                )
            } catch {
                fputs("MockSkydiveApp error writing log: \(error)\n", stderr)
            }

            if config.fixture == .controlsIdleTwice || config.fixture?.isIdleVoice == true { return }
            if config.fixture == .controlsReturnUnconfirmed || config.fixture == .controlsUnconfirmed ||
               config.fixture == .controlsHiddenUnconfirmed || config.fixture == .controlsTextUnconfirmed {
                // Keep the original text and voice buttons visible to catch retries.
                return
            }
            let keepBackdrop = config.fixture == .backdropUnconfirmed
            voiceFixture?.dismiss(keepingBackdrop: keepBackdrop)
            launcherPanel.dismiss()
            state = .working
            if !keepBackdrop {
                workingOverlay.showWorking(command: validated, reportVisibility: config.fixture != .unconfirmed)
            }

            let durationNanos = UInt64(config.workDurationSeconds * 1_000_000_000)
            workCompletionTask?.cancel()
            workCompletionTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: durationNanos)
                guard !Task.isCancelled else { return }
                self?.finishWorking()
            }
        }
    }

    private func finishWorking() {
        workingOverlay.hide()
        voiceFixture?.dismiss()
        state = .closed
        workCompletionTask = nil
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "MockSkydive")
        appMenu.addItem(
            withTitle: "Toggle Composer",
            action: #selector(toggleComposerMenuAction(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(
            withTitle: "Stop MockSkydive",
            action: #selector(stopSessionMenuAction(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit MockSkydive",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
