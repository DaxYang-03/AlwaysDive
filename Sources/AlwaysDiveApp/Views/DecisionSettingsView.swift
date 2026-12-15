import AlwaysDiveCore
import AppKit
import SwiftUI

/// Native macOS 26 grouped form for trigger judgment, sensitivity tiers, and quiet live check.
struct DecisionSettingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var showAdvanced = false
    @State private var promptDraft = ""

    private var presetsForCurrentMode: [DecisionPreset] {
        PresetCatalog.decisionPresets(mode: viewModel.config.decision.mode)
    }

    private var isPromptCustomized: Bool {
        if viewModel.isDecisionPromptCustomized {
            return true
        }
        let trimmedDraft = promptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDefault = DecisionPromptBuilder.defaultDecisionPrompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedDraft != trimmedDefault
    }

    var body: some View {
        Form {
            Section {
                Picker(
                    "判断方式",
                    selection: Binding(
                        get: { viewModel.config.decision.mode },
                        set: { mode in viewModel.selectDecisionMode(mode) }
                    )
                ) {
                    Text("云端").tag(DecisionMode.cloud)
                    Text("本地").tag(DecisionMode.local)
                }
                .pickerStyle(.segmented)

                Picker(
                    selection: Binding(
                        get: { viewModel.config.decision.presetID },
                        set: { presetID in viewModel.selectDecisionPreset(id: presetID) }
                    )
                ) {
                    ForEach(presetsForCurrentMode) { preset in
                        Text(PresetLocalization.decisionPickerTitle(for: preset))
                            .tag(preset.id)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("模型")
                        if let preset = viewModel.currentDecisionPreset {
                            InfoHintButton(text: PresetLocalization.decisionHint(for: preset))
                        }
                    }
                }

                if let keyAccount = requiredKeychainAccount(for: viewModel.config.decision.protocolKind) {
                    KeychainSecretRow(
                        title: keyTitle(for: viewModel.config.decision.protocolKind),
                        presence: viewModel.secretPresence(for: keyAccount),
                        placeholder: viewModel.config.decision.protocolKind == .customSystemOne ? "无鉴权可留空" : "粘贴密钥",
                        onSave: { value in viewModel.saveSecret(value, for: keyAccount) },
                        onDelete: { viewModel.deleteSecret(for: keyAccount) }
                    )
                }

                if viewModel.config.decision.protocolKind == .cloudflareClef {
                    TextField(
                        "Account ID",
                        text: Binding(
                            get: { viewModel.config.decision.cloudflareAccountID ?? "" },
                            set: { value in
                                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                                viewModel.config.decision.cloudflareAccountID = trimmed.isEmpty ? nil : trimmed
                                viewModel.saveConfig()
                            }
                        ),
                        prompt: Text("输入 Cloudflare Account ID")
                    )
                }
            }

            Section {
                Picker(
                    selection: Binding(
                        get: { viewModel.triggerSensitivity },
                        set: { sensitivity in viewModel.triggerSensitivity = sensitivity }
                    )
                ) {
                    ForEach(TriggerSensitivity.allCases) { tier in
                        Text(tier.title).tag(tier)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("触发灵敏度")
                        InfoHintButton(text: "严格模式更少在日常聊天时误唤起；灵敏模式更容易响应简短口令。")
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("试一句") {
                HStack(spacing: 8) {
                    TextField(
                        "",
                        text: $viewModel.decisionTestInput,
                        prompt: Text("输入一句话试试会不会唤起")
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        Task { await viewModel.runDecisionDryRun() }
                    }

                    Button {
                        Task { await viewModel.runDecisionDryRun() }
                    } label: {
                        if viewModel.isTestingDecision {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 36)
                        } else {
                            Text("测试")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(
                        viewModel.isTestingDecision
                            || viewModel.decisionTestInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }

                if let result = viewModel.decisionTestResult {
                    let passes = result.route == .triggerSkydive
                        && result.triggerProbability >= viewModel.config.decision.triggerThreshold
                    LabeledContent("结果") {
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(result.route.previewColor(passesThreshold: passes))
                                    .frame(width: 7, height: 7)
                                Text(result.route.previewLabel(passesThreshold: passes))
                                    .foregroundStyle(.primary)
                            }

                            Text(String(format: "%.2f", result.triggerProbability))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let error = viewModel.decisionTestError {
                    LabeledContent("结果") {
                        Text(error)
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }

            Section {
                DisclosureGroup("高级选项", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("判断提示词")
                            Spacer()
                            Button("恢复默认") {
                                viewModel.resetDecisionPrompt()
                                promptDraft = DecisionPromptBuilder.defaultDecisionPrompt
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            .disabled(!isPromptCustomized)
                        }

                        TextEditor(text: $promptDraft)
                            .font(.callout)
                            .frame(height: 94)
                            .padding(4)
                            .scrollContentBackground(.hidden)
                            .background(
                                Color(nsColor: .textBackgroundColor),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.75)
                            )
                            .onChange(of: promptDraft) { _, updated in
                                viewModel.updateDecisionPrompt(updated)
                            }
                    }

                    TextField(
                        "模型名称",
                        text: Binding(
                            get: { viewModel.config.decision.modelID },
                            set: { value in
                                viewModel.config.decision.modelID = value
                                viewModel.saveConfig()
                            }
                        )
                    )

                    TextField(
                        "接口地址",
                        text: Binding(
                            get: { viewModel.config.decision.endpoint },
                            set: { value in
                                viewModel.config.decision.endpoint = value
                                viewModel.saveConfig()
                            }
                        )
                    )
                }
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .onAppear {
            promptDraft = viewModel.effectiveDecisionPrompt
        }
    }

    private func requiredKeychainAccount(for kind: DecisionProtocolKind) -> String? {
        switch kind {
        case .openAIDecisions:
            return "OPENAI_API_KEY"
        case .geminiDecisions:
            return "GEMINI_API_KEY"
        case .typeSafeJev:
            return "TYPESAFE_API_KEY"
        case .cloudflareClef:
            return "CLOUDFLARE_AUTH_TOKEN"
        case .customSystemOne:
            return "CUSTOM_DECISION_API_KEY"
        case .ollamaSystemOne, .localChatGate:
            return nil
        }
    }

    private func keyTitle(for kind: DecisionProtocolKind) -> String {
        switch kind {
        case .cloudflareClef:
            return "API Token"
        case .customSystemOne:
            return "API Key（可选）"
        default:
            return "API Key"
        }
    }
}
