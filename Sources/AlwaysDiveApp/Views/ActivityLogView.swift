import AlwaysDiveCore
import SwiftUI

extension PipelineEvent {
    var deliveryFailureMessage: String? {
        let prefix = "inject_error: "
        guard let note, note.hasPrefix(prefix) else { return nil }
        return String(note.dropFirst(prefix.count))
    }
}

struct CopyUnsentCommandButton: View {
    let viewModel: AppViewModel
    let eventID: UUID

    var body: some View {
        Button("复制未发送指令", systemImage: "doc.on.doc") {
            Task { await viewModel.copyUnsentCommand(for: eventID) }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .fixedSize()
        .help("仅保留最近一条，最长两分钟。点击复制到本机剪贴板，不会自动重发。")
    }
}

/// Minimal single-line chronological history of heard utterances and outcomes.
struct ActivityLogView: View {
    @Bindable var viewModel: AppViewModel

    private var sortedEvents: [PipelineEvent] {
        viewModel.snapshot.recentEvents.sorted { $0.timestamp > $1.timestamp }
    }

    var body: some View {
        Group {
            if sortedEvents.isEmpty {
                ContentUnavailableView("暂无记录", systemImage: "waveform")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(sortedEvents) { event in
                    eventRow(event)
                }
                .listStyle(.inset)
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
        .safeAreaBar(edge: .bottom) {
            HStack {
                Text("共 \(sortedEvents.count) 条记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer()

                Button("清空", role: .destructive) {
                    Task { await viewModel.clearActivityLog() }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(sortedEvents.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func eventRow(_ event: PipelineEvent) -> some View {
        let displayText = event.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let outcomeText: String
        let outcomeColor: Color

        if event.injected, let method = event.injectionResult?.deliveryMethod {
            let input = method == .targetedUnicode ? "定向按键" : "输入框直写"
            switch event.injectionResult?.submissionMethod {
            case .axPress: outcomeText = input + " · 点击发送"
            case .targetedReturn: outcomeText = input + " · 定向回车"
            case nil: outcomeText = input
            }
            outcomeColor = .green
        } else if let failure = event.injectionResult?.errorMessage {
            outcomeText = failure
            outcomeColor = .orange
        } else if let failure = event.deliveryFailureMessage {
            outcomeText = failure
            outcomeColor = .orange
        } else if let decision = event.decision {
            outcomeText = decision.route.historyLabel(injected: event.injected)
            outcomeColor = decision.route.historyColor(injected: event.injected)
        } else {
            outcomeText = "已忽略"
            outcomeColor = .secondary
        }

        return HStack(spacing: 12) {
            Text(Self.timeFormatter.string(from: event.timestamp))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)

            Text(displayText.isEmpty ? (event.deliveryFailureMessage == nil ? "无有效文本" : "指令投递") : displayText)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(displayText)

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 4) {
                Text(outcomeText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(outcomeColor)
                    .lineLimit(event.deliveryFailureMessage == nil ? 1 : 2)
                    .help(outcomeText)

                if event.deliveryFailureMessage != nil, viewModel.snapshot.unsentCommandEventID == event.id {
                    CopyUnsentCommandButton(viewModel: viewModel, eventID: event.id)
                }
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}
