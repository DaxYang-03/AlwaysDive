import AlwaysDiveCore
import AppKit
import SwiftUI

/// Brings the native SwiftUI Settings window to the front reliably from an `LSUIElement` menu bar app.
@MainActor
enum SettingsWindowPresenter {
    static func focusExistingSettingsWindow() -> Bool {
        NSApp.activate()
        let settingsWindow = NSApp.windows.first { window in
            window.identifier?.rawValue == "com_apple_SwiftUI_Settings_window"
                || (window.canBecomeKey && !(window is NSPanel) && window.isVisible)
        }
        guard let settingsWindow else { return false }
        settingsWindow.orderFrontRegardless()
        settingsWindow.makeKeyAndOrderFront(nil)
        return true
    }

    static func open(using action: OpenSettingsAction) {
        NSApp.activate()
        action()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000)
            _ = focusExistingSettingsWindow()
        }
    }

    static func openViaAppKitAction() {
        NSApp.activate()
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 80_000_000)
            _ = focusExistingSettingsWindow()
        }
    }
}

/// Manages menu bar app lifecycle, launch/reopen Settings presentation, and clean async shutdown.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openSettingsHandler: (() -> Void)?
    weak var viewModel: AppViewModel?
    private var hasOpenedLaunchSettings = false
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let viewModel else { return }

        Task { @MainActor in
            await viewModel.bootstrap()
        }

        if viewModel.launchOptions.shouldOpenSettingsOnLaunch {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                self?.presentSettingsForLaunchIfNeeded()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettingsWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let viewModel, !isTerminating else {
            return .terminateNow
        }
        isTerminating = true
        Task { @MainActor in
            await viewModel.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func presentSettingsForLaunchIfNeeded() {
        guard !hasOpenedLaunchSettings else { return }
        hasOpenedLaunchSettings = true
        openSettingsWindow()
    }

    func openSettingsWindow() {
        if SettingsWindowPresenter.focusExistingSettingsWindow() {
            return
        }

        if let openSettingsHandler {
            openSettingsHandler()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                if !SettingsWindowPresenter.focusExistingSettingsWindow() {
                    SettingsWindowPresenter.openViaAppKitAction()
                }
            }
            return
        }

        SettingsWindowPresenter.openViaAppKitAction()
    }
}

/// Renders the dynamic menu bar symbol and bridges SwiftUI's `openSettings` action to AppDelegate.
private struct MenuBarStatusLabel: View {
    let viewModel: AppViewModel
    let appDelegate: AppDelegate

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Image(systemName: viewModel.snapshot.status.menuBarSymbolName)
            .symbolRenderingMode(.hierarchical)
            .accessibilityLabel("AlwaysDive \(viewModel.snapshot.status.plainChineseLabel)")
            .onAppear {
                appDelegate.openSettingsHandler = { [openSettings] in
                    SettingsWindowPresenter.open(using: openSettings)
                }
                if viewModel.launchOptions.shouldOpenSettingsOnLaunch {
                    appDelegate.presentSettingsForLaunchIfNeeded()
                }
            }
    }
}

/// Entry point for the native macOS 26 AlwaysDive menu bar app.
@main
struct AlwaysDiveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var viewModel: AppViewModel

    init() {
        let launchOptions = AppLaunchOptions.parse()
        let vm = AppViewModel(launchOptions: launchOptions)
        _viewModel = State(initialValue: vm)
        appDelegate.viewModel = vm
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(viewModel: viewModel)
        } label: {
            MenuBarStatusLabel(
                viewModel: viewModel,
                appDelegate: appDelegate
            )
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsWindowView(viewModel: viewModel)
        }
    }
}
