import AlwaysDiveCore
import SwiftUI

/// Native macOS 26 grouped form for local and online speech recognition settings.
struct ASRSettingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var showAdvanced = false

    private var presetsForCurrentMode: [ASRPreset] {
        PresetCatalog.asrPresets(mode: viewModel.config.asr.mode)
    }

    var body: some View {
        Form {
            Section {
                Picker(
                    "识别方式",
                    selection: Binding(
                        get: { viewModel.config.asr.mode },
                        set: { mode in viewModel.selectASRMode(mode) }
                    )
                ) {
                    Text("本地").tag(ASRMode.local)
                    Text("在线").tag(ASRMode.online)
                }
                .pickerStyle(.segmented)

                Picker(
                    selection: Binding(
                        get: { viewModel.config.asr.presetID },
                        set: { presetID in viewModel.selectASRPreset(id: presetID) }
                    )
                ) {
                    ForEach(presetsForCurrentMode) { preset in
                        Text(PresetLocalization.asrPickerTitle(for: preset))
                            .tag(preset.id)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(viewModel.config.asr.mode == .local ? "模型" : "服务")
                        if let preset = viewModel.currentASRPreset {
                            InfoHintButton(text: PresetLocalization.asrHint(for: preset))
                        }
                    }
                }

                if viewModel.config.asr.mode == .local {
                    localModelStatusRow
                }
            }

            if viewModel.config.asr.mode == .online {
                ASRProtocolConfigSection(viewModel: viewModel)
            }

            Section {
                DisclosureGroup("高级选项", isExpanded: $showAdvanced) {
                    ASRAdvancedOptionsRows(viewModel: viewModel)
                }
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .task(id: viewModel.config.asr.mode) {
            if viewModel.config.asr.mode == .local {
                await viewModel.refreshLocalModelAvailability()
            }
        }
    }

    private var localModelStatusRow: some View {
        LabeledContent("模型状态") {
            switch viewModel.currentLocalModelState {
            case .ready:
                Label("已就绪", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)

            case .downloading:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在下载...")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

            case .notDownloaded(let sizeHintMB):
                HStack(spacing: 8) {
                    if let sizeHintMB {
                        Text("未下载（约 \(sizeHintMB) MB）")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("未下载")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Button("下载") {
                        Task { await viewModel.downloadSelectedLocalModel() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

            case .failed(let message, let detail):
                HStack(spacing: 6) {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let detail {
                        InfoHintButton(text: detail)
                    }

                    Button("重试") {
                        Task { await viewModel.downloadSelectedLocalModel() }
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}
