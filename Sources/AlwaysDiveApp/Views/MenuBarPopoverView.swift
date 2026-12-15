import AlwaysDiveCore
import AppKit
import SwiftUI

/// Minimal 296 pt native macOS 26 menu bar popover inspired by Control Center.
struct MenuBarPopoverView: View {
    @Bindable var viewModel: AppViewModel

    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            topRow

            if let callout = activeCallout {
                Divider()
                calloutRow(callout)
            }

            if let recent = latestUtteranceRow {
                Divider()
                HStack(spacing: 8) {
                    Text(recent.text)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(viewModel.snapshot.lastEvent?.deliveryFailureMessage == nil ? 1 : 2)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    Text(recent.outcome)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(recent.color)
                }
                if let event = viewModel.snapshot.lastEvent, event.deliveryFailureMessage != nil,
                   viewModel.snapshot.unsentCommandEventID == event.id {
                    CopyUnsentCommandButton(viewModel: viewModel, eventID: event.id)
                }
            }

            Divider()

            footerRow
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: DesignTokens.Layout.popoverWidth)
        .task {
            await viewModel.refreshDiagnostics()
        }
    }

    // MARK: - Top Row

    private var topRow: some View {
        HStack(spacing: 8) {
            Text("AlwaysDive")
                .font(.headline)
                .foregroundStyle(.primary)

            if viewModel.isMockTargetActive {
                Text("测试")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 5) {
                Circle()
                    .fill(viewModel.snapshot.status.indicatorColor)
                    .frame(width: 6, height: 6)

                Text(viewModel.snapshot.status.plainChineseLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Toggle(
                "语音监听",
                isOn: Binding(
                    get: { viewModel.isListening },
                    set: { enabled in
                        Task { await viewModel.setListening(enabled) }
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }

    // MARK: - Conditional Single-Line Callout

    private enum PopoverCallout {
        case error(String)
        case missingMicrophone
        case missingAccessibility
        case voiceModeAdvisory
    }

    private var activeCallout: PopoverCallout? {
        if let rawError = viewModel.snapshot.status.errorDetail {
            return .error(UserFacingErrorFormatter.format(rawMessage: rawError))
        }
        if viewModel.needsMicrophonePermission {
            return .missingMicrophone
        }
        if viewModel.needsAccessibilityPermission {
            return .missingAccessibility
        }
        if viewModel.needsVoiceModeWarning {
            return .voiceModeAdvisory
        }
        return nil
    }

    @ViewBuilder
    private func calloutRow(_ callout: PopoverCallout) -> some View {
        switch callout {
        case .error(let message):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)

                Text(message)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Button("查看") {
                    viewModel.selectedSettingsSection = .asr
                    SettingsWindowPresenter.open(using: openSettings)
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.borderless)
            }

        case .missingMicrophone:
            HStack(spacing: 6) {
                Image(systemName: "mic.slash.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)

                Text("需要麦克风权限")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button("去开启") {
                    Task { await viewModel.requestMicrophonePermission() }
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.borderless)
            }

        case .missingAccessibility:
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)

                Text("需要辅助功能权限")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button("去开启") {
                    viewModel.openSystemSettings(pane: .accessibility)
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.borderless)
            }

        case .voiceModeAdvisory:
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.blue)

                Text("建议 Skydive 改为文字优先")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                InfoHintButton(text: "在 Skydive 浮层中改为文字优先输入，可以避免唤起时自动建立语音连接消耗额度。")
            }
        }
    }

    // MARK: - Recent Utterance

    private var latestUtteranceRow: (text: String, outcome: String, color: Color)? {
        if let reason = viewModel.snapshot.lastEvent?.deliveryFailureMessage {
            return (reason, "投递失败", .orange)
        }
        if let event = viewModel.snapshot.lastEvent,
           !event.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let outcome: String
            let color: Color
            if let result = event.injectionResult, !result.succeeded, result.submissionMethod != nil {
                outcome = "发送未确认"
                color = .orange
            } else if let decision = event.decision {
                outcome = decision.route.historyLabel(injected: event.injected)
                color = decision.route.historyColor(injected: event.injected)
            } else {
                outcome = "已忽略"
                color = .secondary
            }
            return (event.transcript, outcome, color)
        }

        if let pending = viewModel.snapshot.pendingWaitMoreTranscript,
           !pending.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (pending, "未说完", .orange)
        }

        return nil
    }

    // MARK: - Footer

    private var footerRow: some View {
        HStack {
            Button("设置...") {
                SettingsWindowPresenter.open(using: openSettings)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(",", modifiers: .command)

            Spacer()

            Button("退出") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .keyboardShortcut("q", modifiers: .command)
        }
        .font(.callout)
    }
}
