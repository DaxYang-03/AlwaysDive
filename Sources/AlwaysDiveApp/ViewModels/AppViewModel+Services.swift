import AlwaysDiveCore
import AppKit
import Foundation

extension AppViewModel {
    // MARK: - Keychain Secrets

    func secretPresence(for account: String) -> SecretPresenceState {
        _ = keychainRevision
        switch keychainStore.source(for: account) {
        case .keychain:
            return .savedInKeychain
        case .environment:
            return .providedByEnvironment
        case .missing:
            return .missing
        }
    }

    func saveSecret(_ value: String, for account: String) -> String? {
        do {
            try keychainStore.setSecret(value, for: account)
            keychainRevision += 1
            scheduleProviderSync()
            return nil
        } catch {
            return UserFacingErrorFormatter.format(error)
        }
    }

    func deleteSecret(for account: String) -> String? {
        do {
            try keychainStore.deleteSecret(for: account)
            keychainRevision += 1
            scheduleProviderSync()
            return nil
        } catch {
            return UserFacingErrorFormatter.format(error)
        }
    }

    // MARK: - Audio Devices, Permissions & Skydive Diagnostics

    func refreshAudioDevices() {
        audioDevices = CoreAudioDeviceManager.listInputDevices()
    }

    func refreshDiagnostics() async {
        let bridge = skydiveBuilder.makeBridge(config: config.skydive)
        diagnostics = await bridge.diagnostics()

        if let coordinator {
            _ = await coordinator.refreshSkydiveState()
        }
    }

    func requestMicrophonePermission() async {
        let granted = await CoreAudioDeviceManager.requestMicrophonePermission()
        await refreshDiagnostics()
        if !granted {
            openSystemSettings(pane: .microphone)
        }
    }

    func openSystemSettings(pane: SystemSettingsPane) {
        guard let url = pane.url else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Invisible Local Model Management

    func refreshCachedLocalModels() {
        installedLocalModelIDs = Self.scanDiskCachedLocalModels()
    }

    func refreshLocalModelAvailability() async {
        let diskInstalled = Self.scanDiskCachedLocalModels()
        installedLocalModelIDs = diskInstalled
        guard await localSupervisor.isHealthy() else { return }
        do {
            let models = try await localSupervisor.listModels()
            localModels = models
            installedLocalModelIDs = Set(models.filter(\.installed).map(\.id))
        } catch {
            // Keep on-disk cache state quietly if background check fails.
        }
    }

    func downloadSelectedLocalModel() async {
        let targetModel = config.asr.modelID
        guard downloadingModelID == nil else { return }

        downloadingModelID = targetModel
        clearLocalModelError()
        defer { downloadingModelID = nil }

        do {
            _ = try await localSupervisor.ensureModel(modelID: targetModel)
            installedLocalModelIDs.insert(targetModel)
            await refreshLocalModelAvailability()
        } catch {
            localModelErrorModelID = targetModel
            localModelErrorMessage = UserFacingErrorFormatter.format(error)
            localModelErrorHint = UserFacingErrorFormatter.conciseTroubleshootingHint(for: error)
        }
    }

    func restartLocalService() async {
        guard !isRestartingLocalService else { return }
        isRestartingLocalService = true
        clearLocalModelError()
        defer { isRestartingLocalService = false }

        await localSupervisor.stop()
        do {
            try await localSupervisor.ensureRunning(requiredModelID: config.asr.modelID)
            await refreshLocalModelAvailability()
        } catch {
            localModelErrorModelID = config.asr.modelID
            localModelErrorMessage = UserFacingErrorFormatter.format(error)
            localModelErrorHint = UserFacingErrorFormatter.conciseTroubleshootingHint(for: error)
        }
    }

    static func scanDiskCachedLocalModels() -> Set<String> {
        let fm = FileManager.default
        let cacheRoot: URL
        if let envDir = ProcessInfo.processInfo.environment["ALWAYSDIVE_MODEL_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envDir.isEmpty {
            cacheRoot = URL(fileURLWithPath: (envDir as NSString).expandingTildeInPath)
        } else {
            cacheRoot = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/AlwaysDive/models", isDirectory: true)
        }

        let checks: [(id: String, candidates: [(subdir: String, files: [String])])] = [
            (
                "sensevoice-small",
                [
                    ("sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17", ["model.int8.onnx", "tokens.txt"]),
                    ("sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17", ["model.int8.onnx", "tokens.txt"]),
                ]
            ),
            (
                "qwen3-asr-0.6b",
                [("qwen3-asr-0.6b-mlx", ["config.json", "model.safetensors"])]
            ),
            (
                "fun-asr-nano",
                [("fun-asr-nano-2512-mlx", ["config.json", "model.safetensors"])]
            ),
            (
                "whisper-large-v3-turbo",
                [
                    ("whisper-large-v3-turbo-mlx", ["config.json", "weights.safetensors"]),
                    ("whisper-large-v3-turbo-ct2", ["config.json", "model.bin"]),
                ]
            ),
        ]

        var ready = Set<String>()
        for entry in checks {
            for candidate in entry.candidates {
                let dir = cacheRoot.appendingPathComponent(candidate.subdir, isDirectory: true)
                let allPresent = candidate.files.allSatisfy { file in
                    let path = dir.appendingPathComponent(file).path
                    guard let attrs = try? fm.attributesOfItem(atPath: path),
                          let size = attrs[.size] as? NSNumber else {
                        return false
                    }
                    return size.int64Value > 0
                }
                if allPresent {
                    ready.insert(entry.id)
                    break
                }
            }
        }
        return ready
    }

    // MARK: - Decision Prompt Customization

    var effectiveDecisionPrompt: String {
        DecisionPromptBuilder.resolvedInstruction(customPrompt: config.decision.customSystemPrompt)
    }

    var isDecisionPromptCustomized: Bool {
        guard let custom = config.decision.customSystemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !custom.isEmpty else {
            return false
        }
        return custom != DecisionPromptBuilder.defaultDecisionPrompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func updateDecisionPrompt(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultTrimmed = DecisionPromptBuilder.defaultDecisionPrompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nextCustom: String? = (trimmed.isEmpty || trimmed == defaultTrimmed) ? nil : value
        guard config.decision.customSystemPrompt != nextCustom else { return }
        config.decision.customSystemPrompt = nextCustom
        saveConfig()
    }

    func resetDecisionPrompt() {
        guard config.decision.customSystemPrompt != nil else { return }
        config.decision.customSystemPrompt = nil
        saveConfig()
    }

    // MARK: - Live Decision Dry-Run Test

    func runDecisionDryRun(transcript: String? = nil) async {
        let text = (transcript ?? decisionTestInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        isTestingDecision = true
        decisionTestError = nil
        defer { isTestingDecision = false }

        await syncCoordinatorProviders()

        do {
            if let coordinator {
                decisionTestResult = try await coordinator.dryRunDecision(transcript: text)
            } else {
                let provider = try decisionBuilder.makeProvider(
                    config: config.decision,
                    secrets: keychainStore
                )
                let context = DecisionContext(
                    transcript: text,
                    foregroundAppName: NSWorkspace.shared.frontmostApplication?.localizedName,
                    skydiveState: diagnostics.state
                )
                decisionTestResult = try await provider.decide(context)
            }
        } catch {
            decisionTestResult = nil
            decisionTestError = UserFacingErrorFormatter.format(error)
        }
    }
}
