import AlwaysDiveCore
import AppKit
import Foundation
import Observation

/// Main-actor observable state container decoupling SwiftUI views from AlwaysDiveCore actors.
@MainActor
@Observable
final class AppViewModel {
    // MARK: - Persisted & Live State

    var config: AppConfig
    var snapshot: PipelineSnapshot
    var diagnostics: SkydiveDiagnostics
    var audioDevices: [AudioInputDevice] = []
    var selectedSettingsSection: SettingsSection = .general

    // Invisible local model management state
    var localModels: [LocalModelStatus] = []
    var installedLocalModelIDs: Set<String> = []
    var downloadingModelID: String?
    var localModelErrorModelID: String?
    var localModelErrorMessage: String?
    var localModelErrorHint: String?
    var isRestartingLocalService: Bool = false

    // Quiet single-line decision test state
    var decisionTestInput: String = ""
    var isTestingDecision: Bool = false
    var decisionTestResult: DecisionResult?
    var decisionTestError: String?

    // Monotonic counter triggering SwiftUI re-evaluation when Keychain items change
    var keychainRevision: Int = 0
    var lastPersistenceError: String?

    let launchOptions: AppLaunchOptions

    // MARK: - Core Dependencies

    let configStore: ConfigStore
    let keychainStore: KeychainStore
    let skydiveBuilder: SkydiveBridgeFactory
    let decisionBuilder: DecisionProviderFactory
    var localSupervisor: LocalASRSupervisor
    var localSupervisorURL: String
    var coordinator: VoiceGateCoordinator?
    private var snapshotTask: Task<Void, Never>?
    private var providerSyncTask: Task<Void, Never>?
    private var hasBootstrapped: Bool = false

    // MARK: - Init

    init(
        launchOptions: AppLaunchOptions = .parse(),
        configStore: ConfigStore = ConfigStore(),
        keychainStore: KeychainStore = KeychainStore()
    ) {
        self.launchOptions = launchOptions
        self.configStore = configStore
        self.keychainStore = keychainStore
        self.skydiveBuilder = SkydiveBridgeFactory()
        self.decisionBuilder = DecisionProviderFactory()

        var loadedConfig = configStore.load()
        if launchOptions.targetOverride == .mock {
            loadedConfig.skydive.targetMode = .mock
            loadedConfig.skydive.bundleIdentifier = SkydiveTargetMode.mock.defaultBundleIdentifier
        } else {
            loadedConfig.skydive.targetMode = .real
            loadedConfig.skydive.bundleIdentifier = SkydiveTargetMode.real.defaultBundleIdentifier
        }
        self.config = loadedConfig

        if let initialSection = launchOptions.initialSettingsSection {
            self.selectedSettingsSection = initialSection
        }

        let normalizedRuntimeURL = loadedConfig.asr.localRuntimeURL
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.localSupervisorURL = normalizedRuntimeURL
        self.localSupervisor = LocalASRSupervisor(baseURL: normalizedRuntimeURL)
        self.snapshot = PipelineSnapshot(
            status: .idle,
            inputLevel: 0,
            skydiveState: .notInstalled,
            activeASRLabel: loadedConfig.asr.modelID,
            activeDecisionLabel: loadedConfig.decision.modelID
        )
        self.diagnostics = SkydiveDiagnostics(
            isInstalled: false,
            accessibilityGranted: AXIsProcessTrusted(),
            microphoneGranted: CoreAudioDeviceManager.microphonePermissionGranted(),
            bundleIdentifier: loadedConfig.skydive.bundleIdentifier,
            state: .notInstalled
        )

        self.installedLocalModelIDs = Self.scanDiskCachedLocalModels()
        self.coordinator = makeInitialCoordinator(for: loadedConfig)
    }

    // MARK: - Derived Properties

    var isMockTargetActive: Bool {
        launchOptions.targetOverride == .mock
    }

    var isListening: Bool {
        snapshot.status.isRunning
    }

    var needsAccessibilityPermission: Bool {
        !diagnostics.accessibilityGranted
    }

    var needsMicrophonePermission: Bool {
        !diagnostics.microphoneGranted
    }

    var needsVoiceModeWarning: Bool {
        !isMockTargetActive
            && !config.skydive.prefersVoiceWithEditor
            && diagnostics.isInstalled
            && diagnostics.recommendsTextModeSwitch
    }

    var currentASRPreset: ASRPreset? {
        PresetCatalog.asrPreset(id: config.asr.presetID)
    }

    var currentDecisionPreset: DecisionPreset? {
        PresetCatalog.decisionPreset(id: config.decision.presetID)
    }

    var currentLocalModelState: LocalModelInstallState {
        let modelID = config.asr.modelID
        if downloadingModelID == modelID {
            return .downloading
        }
        if installedLocalModelIDs.contains(modelID) {
            return .ready
        }
        if localModelErrorModelID == modelID, let message = localModelErrorMessage {
            return .failed(message: message, detail: localModelErrorHint)
        }
        let runtimeHint = localModels.first { $0.id == modelID }?.sizeHintMB
        let catalogHint = currentASRPreset?.estimatedMemoryMB
        return .notDownloaded(sizeHintMB: runtimeHint ?? catalogHint)
    }

    var triggerSensitivity: TriggerSensitivity {
        get { TriggerSensitivity.from(threshold: config.decision.triggerThreshold) }
        set {
            config.decision.triggerThreshold = newValue.thresholdValue
            saveConfig()
        }
    }

    // MARK: - Lifecycle

    func bootstrap() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        refreshAudioDevices()
        await subscribeToCoordinator()
        await refreshDiagnostics()
        refreshCachedLocalModels()

        if config.asr.mode == .local {
            await refreshLocalModelAvailability()
        }

        if launchOptions.shouldStartListening(autoStart: config.enableGateOnLaunch) {
            await setListening(true)
        }
    }

    func shutdown() async {
        snapshotTask?.cancel()
        snapshotTask = nil
        providerSyncTask?.cancel()
        providerSyncTask = nil

        if let coordinator {
            await coordinator.stop()
        }
        await localSupervisor.stop()
    }

    // MARK: - Listening Control

    func setListening(_ enabled: Bool) async {
        guard let coordinator else { return }

        if !enabled {
            await coordinator.stop()
            return
        }

        if config.asr.mode == .local {
            do {
                try await localSupervisor.ensureReadyForTranscription(modelID: config.asr.modelID)
                installedLocalModelIDs.insert(config.asr.modelID)
                await refreshLocalModelAvailability()
            } catch {
                publishErrorStatus(error.localizedDescription)
                return
            }
        }

        await syncCoordinatorProviders()

        let audioSource = CoreAudioMicrophoneSource(
            deviceUID: config.audioInputDeviceUID,
            sampleRate: 16_000,
            frameDurationMs: 32
        )

        do {
            try await coordinator.start(audioSource: audioSource)
        } catch {
            publishErrorStatus(error.localizedDescription)
        }

        await refreshDiagnostics()
    }

    func clearActivityLog() async {
        guard let coordinator else { return }
        await coordinator.clearEvents()
    }

    func copyUnsentCommand(for id: UUID) async {
        guard snapshot.unsentCommandEventID == id, let coordinator,
              let text = await coordinator.takeUnsentCommand(for: id),
              !Task.isCancelled, snapshot.lastEvent?.id == id, snapshot.status == .listening else { return }
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return }
        item.setData(Data(), forType: PasteboardTransaction.transientType)
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.writeObjects([item])
    }

    // MARK: - Configuration Updates

    func saveConfig() {
        let candidateURL = config.asr.localRuntimeURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        if let parsed = URL(string: candidateURL),
           let scheme = parsed.scheme, !scheme.isEmpty,
           let host = parsed.host, !host.isEmpty {
            config.vad.sileroVADEndpoint = "\(candidateURL)/v1/vad"
            if config.asr.mode == .local {
                config.asr.endpoint = "\(candidateURL)/v1/audio/transcriptions"
            }

            if candidateURL != localSupervisorURL {
                let previousSupervisor = localSupervisor
                localSupervisorURL = candidateURL
                localSupervisor = LocalASRSupervisor(baseURL: candidateURL)
                Task {
                    await previousSupervisor.stop()
                }
            }
        }

        do {
            try configStore.save(config)
            lastPersistenceError = nil
        } catch {
            lastPersistenceError = UserFacingErrorFormatter.format(error)
        }

        scheduleProviderSync()
    }

    func scheduleProviderSync() {
        providerSyncTask?.cancel()
        providerSyncTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.syncCoordinatorProviders()
        }
    }

    func selectAudioInputDevice(_ uid: String?) {
        guard config.audioInputDeviceUID != uid else { return }
        config.audioInputDeviceUID = uid
        saveConfig()
        if isListening {
            Task { await setListening(true) }
        }
    }

    func selectASRMode(_ mode: ASRMode) {
        guard config.asr.mode != mode else { return }
        config.asr.mode = mode
        let presets = PresetCatalog.asrPresets(mode: mode)
        if !presets.contains(where: { $0.id == config.asr.presetID }),
           let preferred = presets.first(where: \.recommended) ?? presets.first {
            PresetCatalog.applyASRPreset(id: preferred.id, to: &config.asr)
        }
        clearLocalModelError()
        saveConfig()
    }

    func selectASRPreset(id: String) {
        PresetCatalog.applyASRPreset(id: id, to: &config.asr)
        clearLocalModelError()
        refreshCachedLocalModels()
        saveConfig()
    }

    func selectDecisionMode(_ mode: DecisionMode) {
        guard config.decision.mode != mode else { return }
        config.decision.mode = mode
        let presets = PresetCatalog.decisionPresets(mode: mode)
        if !presets.contains(where: { $0.id == config.decision.presetID }),
           let preferred = presets.first(where: \.recommended) ?? presets.first {
            PresetCatalog.applyDecisionPreset(id: preferred.id, to: &config.decision)
        }
        decisionTestResult = nil
        decisionTestError = nil
        saveConfig()
    }

    func selectDecisionPreset(id: String) {
        PresetCatalog.applyDecisionPreset(id: id, to: &config.decision)
        decisionTestResult = nil
        decisionTestError = nil
        saveConfig()
    }

    // MARK: - Internal Coordinator Wiring

    func makeRegistry() -> ProviderRegistry {
        ProviderRegistry(
            asrBuilder: ASRProviderFactory(localSupervisor: localSupervisor),
            decisionBuilder: decisionBuilder,
            skydiveBuilder: skydiveBuilder,
            secrets: keychainStore
        )
    }

    func syncCoordinatorProviders() async {
        guard let coordinator, !Task.isCancelled else { return }
        let snapshotConfig = config
        await coordinator.updateConfig(snapshotConfig)
        guard !Task.isCancelled else { return }
        let registry = makeRegistry()
        do {
            let asr = try registry.makeASRProvider(config: snapshotConfig.asr)
            let decision = try registry.makeDecisionProvider(config: snapshotConfig.decision)
            let skydive = registry.makeSkydiveBridge(config: snapshotConfig.skydive)
            guard !Task.isCancelled else { return }
            await coordinator.replaceProviders(asr: asr, decision: decision, skydive: skydive)
        } catch {
            lastPersistenceError = UserFacingErrorFormatter.format(error)
        }
    }

    func clearLocalModelError() {
        localModelErrorModelID = nil
        localModelErrorMessage = nil
        localModelErrorHint = nil
    }

    private func makeInitialCoordinator(for initialConfig: AppConfig) -> VoiceGateCoordinator? {
        let registry = makeRegistry()
        do {
            return try registry.makeCoordinator(config: initialConfig)
        } catch {
            lastPersistenceError = UserFacingErrorFormatter.format(error)
            return nil
        }
    }

    private func subscribeToCoordinator() async {
        guard let coordinator else { return }
        snapshotTask?.cancel()
        let stream = await coordinator.snapshots()
        snapshotTask = Task { [weak self] in
            for await nextSnapshot in stream {
                guard let self, !Task.isCancelled else { break }
                self.snapshot = nextSnapshot
            }
        }
    }

    private func publishErrorStatus(_ message: String) {
        snapshot = PipelineSnapshot(
            status: .error(message),
            inputLevel: 0,
            skydiveState: diagnostics.state,
            lastEvent: snapshot.lastEvent,
            recentEvents: snapshot.recentEvents,
            activeASRLabel: config.asr.modelID,
            activeDecisionLabel: config.decision.modelID
        )
    }
}
