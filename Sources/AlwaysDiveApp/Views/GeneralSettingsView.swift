import AlwaysDiveCore
import SwiftUI

/// Native macOS 26 grouped form for general behavior, microphone, wake shortcut, and permissions.
struct GeneralSettingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var showAdvanced = false

    private static let launchModeHint = "AlwaysDive 在新唤起 Skydive 前设置输入模式，也会影响下次手动打开。已有任务或无法确认目标时不切换。关闭此项会保留 Skydive 当前偏好。"

    private static let wakeShortcutPresets: [(shortcut: SkydiveWakeShortcut, label: String)] = [
        (.defaultControlSpace, "⌃ Space"),
        (
            SkydiveWakeShortcut(
                keyCode: 49,
                modifiers: SkydiveModifierFlags.option,
                displayLabel: "Option + Space"
            ),
            "⌥ Space"
        ),
        (
            SkydiveWakeShortcut(
                keyCode: 49,
                modifiers: SkydiveModifierFlags.control | SkydiveModifierFlags.shift,
                displayLabel: "Control + Shift + Space"
            ),
            "⌃⇧ Space"
        ),
        (
            SkydiveWakeShortcut(
                keyCode: 49,
                modifiers: SkydiveModifierFlags.command | SkydiveModifierFlags.shift,
                displayLabel: "Command + Shift + Space"
            ),
            "⌘⇧ Space"
        ),
    ]

    var body: some View {
        Form {
            Section {
                Toggle(
                    "语音监听",
                    isOn: Binding(
                        get: { viewModel.isListening },
                        set: { enabled in
                            Task { await viewModel.setListening(enabled) }
                        }
                    )
                )

                Toggle(
                    "启动时自动开始监听",
                    isOn: Binding(
                        get: { viewModel.config.enableGateOnLaunch },
                        set: { enabled in
                            viewModel.config.enableGateOnLaunch = enabled
                            viewModel.saveConfig()
                        }
                    )
                )

                LabeledContent("麦克风被其他应用占用时") {
                    HStack(spacing: 4) {
                        Text("自动暂停监听")
                        InfoHintButton(text: "Skydive 或其他应用开始录音时暂停监听，麦克风空闲后自动恢复。只打开文字输入框不影响监听。")
                    }
                }
            }

            Section {
                Picker(
                    "麦克风",
                    selection: Binding(
                        get: { viewModel.config.audioInputDeviceUID },
                        set: { uid in viewModel.selectAudioInputDevice(uid) }
                    )
                ) {
                    Text("跟随系统默认").tag(String?.none)
                    ForEach(viewModel.audioDevices) { device in
                        Text(deviceDisplayLabel(for: device))
                            .tag(Optional(device.uid))
                    }
                }

                if viewModel.isListening || viewModel.snapshot.inputLevel > 0.02 {
                    LabeledContent("输入音量") {
                        ProgressView(value: Double(viewModel.snapshot.inputLevel), total: 1.0)
                            .progressViewStyle(.linear)
                            .frame(width: 180)
                    }
                }

                Picker(
                    selection: Binding(
                        get: { viewModel.config.skydive.wakeShortcut },
                        set: { shortcut in
                            viewModel.config.skydive.wakeShortcut = shortcut
                            viewModel.saveConfig()
                        }
                    )
                ) {
                    ForEach(shortcutChoices, id: \.shortcut) { item in
                        Text(item.label).tag(item.shortcut)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("唤醒快捷键")
                        InfoHintButton(text: "需要快捷键唤起时使用。请与 ChatGPT 设置中的 Skydive 快捷键保持一致。")
                    }
                }

                Picker("Skydive 输入模式", selection: Binding(
                    get: { viewModel.config.skydive.voiceWithEditor == true },
                    set: { enabled in
                        viewModel.config.skydive.voiceWithEditor = enabled
                        viewModel.saveConfig()
                    }
                )) {
                    Text("文字输入").tag(false)
                    Text("语音和输入框").tag(true)
                }
                .disabled(!viewModel.config.skydive.autoSwitchFromVoiceMode)
            } footer: {
                if !viewModel.config.skydive.autoSwitchFromVoiceMode {
                    Text("正在沿用 Skydive 的偏好。可在高级选项中开启自动设置输入模式。")
                } else if viewModel.config.skydive.prefersVoiceWithEditor {
                    Text("复用空闲输入框，按需开启语音。输入框未显示时，指针可能短暂移到文字条的空白处。首句通过输入框发送，接通后可继续说话。Skydive 会占用麦克风，可能消耗语音额度。")
                } else {
                    Text("唤起时优先使用文字输入，也会影响下次手动打开 Skydive 时的输入模式。")
                }
            }

            Section("权限") {
                LabeledContent("麦克风") {
                    if viewModel.diagnostics.microphoneGranted {
                        Text("已允许")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("前往开启") {
                            Task { await viewModel.requestMicrophonePermission() }
                        }
                        .controlSize(.small)
                    }
                }

                LabeledContent {
                    if viewModel.diagnostics.accessibilityGranted {
                        Text("已允许")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("前往开启") {
                            viewModel.openSystemSettings(pane: .accessibility)
                        }
                        .controlSize(.small)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("辅助功能")
                        InfoHintButton(text: "用于唤起 Skydive、写入输入框和确认发送。自动发送不使用剪贴板，已有的草稿会保留。")
                    }
                }

                if viewModel.needsVoiceModeWarning {
                    LabeledContent("Skydive 默认模式") {
                        HStack(spacing: 4) {
                            Text("语音优先")
                                .foregroundStyle(.secondary)
                            InfoHintButton(text: viewModel.config.skydive.autoSwitchFromVoiceMode
                                ? Self.launchModeHint
                                : "AlwaysDive 会避让已有的语音会话。可在高级选项中开启自动设置输入模式。")
                        }
                    }
                }
            }

            Section {
                DisclosureGroup("高级选项", isExpanded: $showAdvanced) {
                    Toggle(isOn: Binding(
                        get: { viewModel.config.skydive.autoSwitchFromVoiceMode },
                        set: { enabled in
                            viewModel.config.skydive.autoSwitchFromVoiceMode = enabled
                            viewModel.saveConfig()
                        }
                    )) {
                        HStack(spacing: 4) {
                            Text("自动设置 Skydive 输入模式")
                            InfoHintButton(text: Self.launchModeHint)
                        }
                    }
                    .accessibilityHint(Text(Self.launchModeHint))

                    Toggle(
                        "未运行时自动打开 Skydive",
                        isOn: Binding(
                            get: { viewModel.config.skydive.allowReopenFallback },
                            set: { enabled in
                                viewModel.config.skydive.allowReopenFallback = enabled
                                viewModel.saveConfig()
                            }
                        )
                    )

                    if viewModel.isMockTargetActive {
                        LabeledContent("测试目标", value: "MockSkydive")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .task {
            viewModel.refreshAudioDevices()
            await viewModel.refreshDiagnostics()
        }
    }

    private var shortcutChoices: [(shortcut: SkydiveWakeShortcut, label: String)] {
        var list = Self.wakeShortcutPresets
        let current = viewModel.config.skydive.wakeShortcut
        if !list.contains(where: { $0.shortcut == current }) {
            list.insert((current, current.displayLabel), at: 0)
        }
        return list
    }

    private func deviceDisplayLabel(for device: AudioInputDevice) -> String {
        let sameNameCount = viewModel.audioDevices.filter { $0.name == device.name }.count
        if sameNameCount > 1 {
            return "\(device.name) (\(String(device.uid.suffix(4))))"
        }
        return device.name
    }
}
