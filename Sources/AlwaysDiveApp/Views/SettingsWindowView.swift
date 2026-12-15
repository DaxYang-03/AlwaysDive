import AlwaysDiveCore
import SwiftUI

/// Native macOS 26 toolbar-tab Settings window with zero sidebar and zero custom titlebar.
struct SettingsWindowView: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        TabView(selection: $viewModel.selectedSettingsSection) {
            Tab("通用", systemImage: "gearshape", value: SettingsSection.general) {
                GeneralSettingsView(viewModel: viewModel)
            }

            Tab("语音", systemImage: "waveform", value: SettingsSection.asr) {
                ASRSettingsView(viewModel: viewModel)
            }

            Tab("判断", systemImage: "bubble.left.and.text.bubble.right", value: SettingsSection.decision) {
                DecisionSettingsView(viewModel: viewModel)
            }

            Tab("记录", systemImage: "clock", value: SettingsSection.activity) {
                ActivityLogView(viewModel: viewModel)
            }
        }
        .frame(
            width: DesignTokens.Layout.settingsWidth,
            height: DesignTokens.Layout.settingsHeight
        )
        .task {
            viewModel.refreshAudioDevices()
            await viewModel.refreshDiagnostics()
        }
    }
}
