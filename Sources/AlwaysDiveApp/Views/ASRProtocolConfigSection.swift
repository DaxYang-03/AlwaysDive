import AlwaysDiveCore
import SwiftUI

/// Minimal protocol-specific credential and advanced option rows for ASRSettingsView.
struct ASRProtocolConfigSection: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        switch viewModel.config.asr.protocolKind {
        case .localSherpaSenseVoice, .localQwen3ASR, .localFunASRNano, .localWhisperTurbo:
            EmptyView()
        case .openAIREST, .openAIRealtimeWS:
            Section {
                secretRow(title: "API Key", account: "OPENAI_API_KEY")
            }
        case .volcengineFlashREST, .volcengineStreamingWS:
            Section {
                secretRow(title: "API Key", account: "VOLCENGINE_API_KEY")
            }
        case .dashScopeREST, .dashScopeRealtimeWS:
            Section {
                secretRow(title: "API Key", account: "DASHSCOPE_API_KEY")
            }
        case .geminiTranscribeREST:
            Section {
                secretRow(title: "API Key", account: "GEMINI_API_KEY")
            }
        case .mistralVoxtralREST:
            Section {
                secretRow(title: "API Key", account: "MISTRAL_API_KEY")
            }
        case .customOpenAIREST, .customRealtimeWS:
            Section {
                TextField(
                    "接口地址",
                    text: Binding(
                        get: { viewModel.config.asr.endpoint },
                        set: { value in
                            viewModel.config.asr.endpoint = value
                            viewModel.saveConfig()
                        }
                    ),
                    prompt: Text("https://...")
                )

                TextField(
                    "模型名称",
                    text: Binding(
                        get: { viewModel.config.asr.modelID },
                        set: { value in
                            viewModel.config.asr.modelID = value
                            viewModel.saveConfig()
                        }
                    ),
                    prompt: Text("model-id")
                )

                secretRow(
                    title: "API Key（可选）",
                    account: "CUSTOM_ASR_API_KEY",
                    placeholder: "无鉴权可留空"
                )
            }
        }
    }

    private func secretRow(
        title: String,
        account: String,
        placeholder: String = "粘贴密钥"
    ) -> some View {
        KeychainSecretRow(
            title: title,
            presence: viewModel.secretPresence(for: account),
            placeholder: placeholder,
            onSave: { value in viewModel.saveSecret(value, for: account) },
            onDelete: { viewModel.deleteSecret(for: account) }
        )
    }
}

/// Collapsible advanced options tucked cleanly at the bottom of the Speech settings tab.
struct ASRAdvancedOptionsRows: View {
    @Bindable var viewModel: AppViewModel

    private var kind: ASRProtocolKind {
        viewModel.config.asr.protocolKind
    }

    private var supportsHotwords: Bool {
        switch kind {
        case .localSherpaSenseVoice, .localQwen3ASR, .localFunASRNano, .localWhisperTurbo,
             .openAIREST, .dashScopeREST, .mistralVoxtralREST, .customOpenAIREST:
            return true
        case .openAIRealtimeWS, .volcengineFlashREST, .volcengineStreamingWS,
             .dashScopeRealtimeWS, .geminiTranscribeREST, .customRealtimeWS:
            return false
        }
    }

    var body: some View {
        Picker(
            "识别语言",
            selection: Binding(
                get: { viewModel.config.asr.languageHint ?? "" },
                set: { value in
                    viewModel.config.asr.languageHint = value.isEmpty ? nil : value
                    viewModel.saveConfig()
                }
            )
        ) {
            Text("自动识别").tag("")
            Text("中文").tag("zh")
            Text("英文").tag("en")
        }

        if supportsHotwords {
            TextField(
                "常用词",
                text: Binding(
                    get: { viewModel.config.asr.hotwordsPrompt ?? "" },
                    set: { value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        viewModel.config.asr.hotwordsPrompt = trimmed.isEmpty ? nil : trimmed
                        viewModel.saveConfig()
                    }
                ),
                prompt: Text("Skydive, Safari, 终端")
            )
        }

        if viewModel.config.asr.mode == .local {
            TextField(
                "本地服务地址",
                text: Binding(
                    get: { viewModel.config.asr.localRuntimeURL },
                    set: { value in
                        viewModel.config.asr.localRuntimeURL = value
                        viewModel.saveConfig()
                    }
                ),
                prompt: Text("http://127.0.0.1:8765")
            )

            LabeledContent("后台服务") {
                Button {
                    Task { await viewModel.restartLocalService() }
                } label: {
                    if viewModel.isRestartingLocalService {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("重启服务")
                    }
                }
                .controlSize(.small)
                .disabled(viewModel.isRestartingLocalService)
            }
        } else if kind != .customOpenAIREST && kind != .customRealtimeWS {
            TextField(
                "模型名称",
                text: Binding(
                    get: { viewModel.config.asr.modelID },
                    set: { value in
                        viewModel.config.asr.modelID = value
                        viewModel.saveConfig()
                    }
                )
            )

            TextField(
                "接口地址",
                text: Binding(
                    get: { viewModel.config.asr.endpoint },
                    set: { value in
                        viewModel.config.asr.endpoint = value
                        viewModel.saveConfig()
                    }
                )
            )
        }

        if kind == .volcengineFlashREST || kind == .volcengineStreamingWS {
            TextField(
                "Resource ID",
                text: Binding(
                    get: { viewModel.config.asr.resourceID ?? "" },
                    set: { value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        viewModel.config.asr.resourceID = trimmed.isEmpty ? nil : trimmed
                        viewModel.saveConfig()
                    }
                ),
                prompt: Text("volc.bigasr.auc_turbo")
            )

            KeychainSecretRow(
                title: "App Key（双密钥）",
                presence: viewModel.secretPresence(for: "VOLCENGINE_APP_KEY"),
                onSave: { value in viewModel.saveSecret(value, for: "VOLCENGINE_APP_KEY") },
                onDelete: { viewModel.deleteSecret(for: "VOLCENGINE_APP_KEY") }
            )

            KeychainSecretRow(
                title: "Access Key（双密钥）",
                presence: viewModel.secretPresence(for: "VOLCENGINE_ACCESS_KEY"),
                onSave: { value in viewModel.saveSecret(value, for: "VOLCENGINE_ACCESS_KEY") },
                onDelete: { viewModel.deleteSecret(for: "VOLCENGINE_ACCESS_KEY") }
            )
        }

        if kind == .dashScopeREST || kind == .dashScopeRealtimeWS {
            TextField(
                "Workspace ID",
                text: Binding(
                    get: { viewModel.config.asr.workspaceID ?? "" },
                    set: { value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        viewModel.config.asr.workspaceID = trimmed.isEmpty ? nil : trimmed
                        viewModel.saveConfig()
                    }
                ),
                prompt: Text("可选")
            )
        }

        if kind == .customRealtimeWS {
            Picker(
                "采样率",
                selection: Binding(
                    get: { viewModel.config.asr.sampleRate },
                    set: { rate in
                        viewModel.config.asr.sampleRate = rate
                        viewModel.saveConfig()
                    }
                )
            ) {
                Text("16 kHz").tag(16_000)
                Text("24 kHz").tag(24_000)
            }
        }
    }
}
