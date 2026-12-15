import AlwaysDiveCore
import Foundation

/// Diagnostics and preset inspection commands (`doctor`, `list-presets`) for AlwaysDiveCLI.
enum CLIDiagnosticsCommands {
    private struct DoctorReport: Encodable {
        let target: String
        let skydive: SkydiveDiagnostics
        let mockSkydive: SkydiveDiagnostics
        let audioInputDevices: [AudioInputDevice]
        let otherProcessInputActivity: CoreAudioInputActivity
        let localASRURL: String
        let localASRHealthy: Bool
        let localASRLoadedModel: String?
        let apiKeySources: [String: String]
        let configPath: String
    }

    private struct PresetsPayload: Encodable {
        let asr: [ASRPreset]
        let decision: [DecisionPreset]
    }

    static func runDoctor(_ args: CLIArguments) async throws {
        let targetRaw = (args.value(for: "target") ?? "real").lowercased()
        let targetMode: SkydiveTargetMode = (targetRaw == "mock") ? .mock : .real
        let configStore = ConfigStore()
        let config = configStore.load()

        let factory = SkydiveBridgeFactory()
        let realBridge = factory.makeBridge(
            config: SkydiveBridgeConfig(
                targetMode: .real,
                bundleIdentifier: SkydiveTargetMode.real.defaultBundleIdentifier
            )
        )
        let mockBridge = factory.makeBridge(
            config: SkydiveBridgeConfig(
                targetMode: .mock,
                bundleIdentifier: SkydiveTargetMode.mock.defaultBundleIdentifier
            )
        )

        let realDiag = await realBridge.diagnostics()
        let mockDiag = await mockBridge.diagnostics()
        let devices = CoreAudioDeviceManager.listInputDevices()

        let localURL = args.value(for: "local-url") ?? config.asr.localRuntimeURL
        let supervisor = LocalASRSupervisor(baseURL: localURL)
        let health = await supervisor.health()

        let keychain = KeychainStore(preferEnvironment: true)
        var keySources: [String: String] = [:]
        for account in KeychainStore.knownAccounts {
            keySources[account] = keychain.source(for: account).rawValue
        }

        let report = DoctorReport(
            target: targetMode.rawValue,
            skydive: realDiag,
            mockSkydive: mockDiag,
            audioInputDevices: devices,
            otherProcessInputActivity: .current(),
            localASRURL: localURL,
            localASRHealthy: health?.isHealthy ?? false,
            localASRLoadedModel: health?.loadedModel,
            apiKeySources: keySources,
            configPath: configStore.fileURL.path
        )

        if args.hasFlag("json") {
            try CLISupport.printJSON(report)
            return
        }

        print("AlwaysDive Doctor")
        print("Config path: \(report.configPath)")
        print("Microphone permission: \(realDiag.microphoneGranted ? "granted" : "not granted")")
        print("Audio input in other processes: \(report.otherProcessInputActivity.rawValue)")
        print("Accessibility permission: \(realDiag.accessibilityGranted ? "granted" : "not granted")")
        print("Real Skydive: installed=\(realDiag.isInstalled) state=\(realDiag.state.rawValue) pid=\(realDiag.pid.map(String.init) ?? "none") inputSetting=\(realDiag.launcherInputSetting ?? "unknown")")
        if realDiag.recommendsTextModeSwitch && !config.skydive.prefersVoiceWithEditor {
            print("  Skydive may start a voice session when opened. Choose text input to avoid this.")
        }
        print("MockSkydive: installed=\(mockDiag.isInstalled) state=\(mockDiag.state.rawValue) pid=\(mockDiag.pid.map(String.init) ?? "none")")
        print("Local ASR runtime (\(localURL)): \(report.localASRHealthy ? "healthy" : "offline") loadedModel=\(report.localASRLoadedModel ?? "none")")
        print("Audio input devices (\(devices.count)):")
        for device in devices {
            let tag = device.isDefault ? " [default]" : ""
            print("  - \(device.name) (uid=\(device.uid), \(Int(device.sampleRate)) Hz, \(device.channelCount) ch)\(tag)")
        }
        print("API credentials:")
        for account in KeychainStore.knownAccounts {
            let source = keySources[account] ?? "missing"
            if source != "missing" {
                print("  - \(account): \(source)")
            }
        }
        if keySources.values.allSatisfy({ $0 == "missing" }) {
            print("  - none configured in Keychain or environment")
        }
    }

    static func runListPresets(_ args: CLIArguments) throws {
        if args.hasFlag("json") {
            try CLISupport.printJSON(
                PresetsPayload(
                    asr: PresetCatalog.asrPresets,
                    decision: PresetCatalog.decisionPresets
                )
            )
            return
        }

        print("ASR Presets (\(PresetCatalog.asrPresets.count)):")
        for preset in PresetCatalog.asrPresets {
            let mem = preset.estimatedMemoryMB.map { ", ~\($0) MB" } ?? ""
            print("  - \(preset.id) [\(preset.mode.rawValue) / \(preset.protocolKind.rawValue)] model=\(preset.modelID)\(mem)")
        }
        print("")
        print("Decision Presets (\(PresetCatalog.decisionPresets.count)):")
        for preset in PresetCatalog.decisionPresets {
            let mem = preset.estimatedMemoryMB.map { ", ~\($0) MB" } ?? ""
            print("  - \(preset.id) [\(preset.mode.rawValue) / \(preset.protocolKind.rawValue)] model=\(preset.modelID)\(mem)")
        }
    }
}
