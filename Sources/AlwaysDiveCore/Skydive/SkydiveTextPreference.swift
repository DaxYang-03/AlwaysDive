import Foundation
import Security

/// A preference is a launch hint. It never establishes the state of a window
/// or grants permission to type, stop recording or submit.
public enum SkydiveTextPreferenceResult: String, Sendable, Equatable {
    case alreadyText, alreadyVoiceWithEditor, updated, disabled, ineligible, unverified, managed
    case unsupported, changed, synchronizeFailed, readbackFailed
}

enum SkydiveTextPreference {
    /// Both supported choices expose an editor. Never request folded voice.
    enum Target: String {
        case text, voiceWithEditor

        init(config: SkydiveBridgeConfig) {
            self = config.prefersVoiceWithEditor ? .voiceWithEditor : .text
        }

        var value: Value { Value(rawValue) }
    }

    enum Value: Equatable {
        case missing, text, voice, voiceWithEditor, unknown

        init(_ value: Any?) {
            guard let value else { self = .missing; return }
            switch value as? String {
            case "text": self = .text
            case "voice": self = .voice
            case "voiceWithEditor": self = .voiceWithEditor
            default: self = .unknown
            }
        }
    }

    protocol Store {
        var isManaged: Bool { get }
        var local: Value { get }
        var effective: Value { get }
        func synchronize() -> Bool
        func set(_ target: Target)
    }

    /// The production domain and key are constants, never a configured bundle
    /// identifier, a plist path, an application group or a helper preference.
    struct Domain: Store {
        private let key = "skydive.launcherInput" as CFString
        private let app: CFString

        init() { app = SkydiveStateMonitor.realBundleIdentifier as CFString }
        init(isolatedTestID: UUID) {
            app = "com.alwaysdive.tests.\(isolatedTestID.uuidString)" as CFString
        }

        var isManaged: Bool { CFPreferencesAppValueIsForced(key, app) }
        var local: Value {
            Value(CFPreferencesCopyValue(key, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
        }
        var effective: Value { Value(CFPreferencesCopyAppValue(key, app)) }
        func synchronize() -> Bool {
            CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        func set(_ target: Target) {
            CFPreferencesSetValue(key, target.rawValue as CFString, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
    }

    static func eligibility(
        config: SkydiveBridgeConfig, state: SkydiveState, pid: pid_t?
    ) -> SkydiveTextPreferenceResult? {
        guard config.autoSwitchFromVoiceMode else { return .disabled }
        guard config.targetMode == .real, config.bundleIdentifier == SkydiveStateMonitor.realBundleIdentifier,
              (state == .closed && (pid ?? 0) > 0)
                || (state == .notRunning && pid == nil && config.allowReopenFallback) else { return .ineligible }
        return nil
    }

    /// A missing key is only meaningful for a version whose schema we know.
    /// Other builds must already advertise a recognized input mode.
    static func knownSchema(_ bundle: Bundle) -> Bool {
        guard let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return false }
        return knownSchema(version: version, build: build)
    }

    static func knownSchema(version: String, build: String) -> Bool {
        (version == "26.1213.1002518" && build == "1002518")
            || (version == "26.1214.1002552" && build == "1002552")
    }

    /// No running process exists yet. Validate the same signed product at
    /// one of the two supported install locations before touching its domain.
    static func verifiedColdInstall(_ url: URL) -> Bool {
        let expected = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/skydive/Skydive.app"),
            URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/Skydive.app")
        ]
        let path = url.standardizedFileURL.path
        guard expected.contains(where: { $0.path == path }), url.resolvingSymlinksInPath().path == path else { return false }
        let rule = "anchor apple generic and identifier \"com.openai.sky.dive\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    static func ensure(
        _ target: Target, in store: some Store, knownSchema: Bool, beforeWrite: () throws -> Void
    ) rethrows -> SkydiveTextPreferenceResult {
        guard store.synchronize() else { return .synchronizeFailed }
        let effective = store.effective
        let requested = target.value
        if effective == requested {
            return target == .voiceWithEditor ? .alreadyVoiceWithEditor : .alreadyText
        }
        guard !store.isManaged else { return .managed }
        guard effective == store.local, effective == .text || effective == .voice || effective == .voiceWithEditor
                || (effective == .missing && knownSchema) else { return .unsupported }
        try beforeWrite()
        // Do not overwrite a concurrent preference change or a host override.
        guard !store.isManaged, store.local == effective, store.effective == effective else { return .changed }
        store.set(target)
        guard store.synchronize() else { return .synchronizeFailed }
        return store.local == requested && store.effective == requested ? .updated : .readbackFailed
    }
}
