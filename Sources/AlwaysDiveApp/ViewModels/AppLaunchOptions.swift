import AlwaysDiveCore
import Foundation

/// macOS System Settings privacy panes linked directly from permission rows.
enum SystemSettingsPane {
    case microphone
    case accessibility

    var url: URL? {
        switch self {
        case .microphone:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }
}

/// Top-level tabs inside the macOS 26 Settings window.
enum SettingsSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case asr
    case decision
    case activity

    var id: String { rawValue }

    static func parse(_ raw: String) -> SettingsSection? {
        switch raw.lowercased() {
        case "general", "skydive":
            return .general
        case "asr", "speech":
            return .asr
        case "decision", "trigger":
            return .decision
        case "activity", "history":
            return .activity
        default:
            return nil
        }
    }
}

/// Parsed command-line launch flags supporting deterministic visual and automated verification.
struct AppLaunchOptions: Sendable, Equatable {
    let targetOverride: SkydiveTargetMode?
    let openSettingsOnLaunch: Bool
    let startInBackground: Bool
    let startPaused: Bool
    let initialSettingsSection: SettingsSection?

    /// Opens Settings on normal interactive launch unless `--background` was passed.
    var shouldOpenSettingsOnLaunch: Bool {
        openSettingsOnLaunch || !startInBackground
    }

    /// Preserve a stopped session when restarting for an update. The user's
    /// auto-start preference still applies on the next ordinary launch.
    func shouldStartListening(autoStart: Bool) -> Bool {
        autoStart && !startPaused
    }

    static func parse(arguments: [String] = ProcessInfo.processInfo.arguments) -> AppLaunchOptions {
        var targetOverride: SkydiveTargetMode?
        var openSettings = false
        var startInBackground = false
        var startPaused = false
        var initialSection: SettingsSection?

        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            if arg == "--open-settings" {
                openSettings = true
            } else if arg == "--background" {
                startInBackground = true
            } else if arg == "--start-paused" {
                startPaused = true
            } else if arg == "--target", index + 1 < arguments.count {
                index += 1
                targetOverride = SkydiveTargetMode(rawValue: arguments[index].lowercased())
            } else if arg.hasPrefix("--target=") {
                let raw = String(arg.dropFirst("--target=".count)).lowercased()
                targetOverride = SkydiveTargetMode(rawValue: raw)
            } else if arg == "--settings-tab", index + 1 < arguments.count {
                index += 1
                initialSection = SettingsSection.parse(arguments[index])
            } else if arg.hasPrefix("--settings-tab=") {
                let raw = String(arg.dropFirst("--settings-tab=".count))
                initialSection = SettingsSection.parse(raw)
            }
            index += 1
        }

        return AppLaunchOptions(
            targetOverride: targetOverride,
            openSettingsOnLaunch: openSettings,
            startInBackground: startInBackground,
            startPaused: startPaused,
            initialSettingsSection: initialSection
        )
    }
}
