import AlwaysDiveCore
import SwiftUI

/// Window dimension constants and semantic presentation mappings for macOS 26 AlwaysDive.
enum DesignTokens {
    enum Layout {
        static let popoverWidth: CGFloat = 296
        static let settingsWidth: CGFloat = 540
        static let settingsHeight: CGFloat = 460
    }
}

/// Three intuitive trigger sensitivity tiers mapped onto `DecisionConfig.triggerThreshold`.
enum TriggerSensitivity: String, CaseIterable, Identifiable, Hashable, Sendable {
    case strict
    case balanced
    case sensitive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .strict:
            return "严格"
        case .balanced:
            return "均衡"
        case .sensitive:
            return "灵敏"
        }
    }

    var thresholdValue: Double {
        switch self {
        case .strict:
            return 0.85
        case .balanced:
            return 0.75
        case .sensitive:
            return 0.65
        }
    }

    static func from(threshold: Double) -> TriggerSensitivity {
        if threshold >= 0.80 {
            return .strict
        }
        if threshold <= 0.70 {
            return .sensitive
        }
        return .balanced
    }
}

/// User-facing state for a locally downloadable speech recognition model.
enum LocalModelInstallState: Equatable, Sendable {
    case ready
    case notDownloaded(sizeHintMB: Int?)
    case downloading
    case failed(message: String, detail: String?)
}

extension GateStatus {
    var plainChineseLabel: String {
        switch self {
        case .idle:
            return "已关闭"
        case .listening:
            return "正在监听"
        case .speechDetected, .transcribing, .deciding:
            return "正在识别"
        case .injecting:
            return "正在投递指令"
        case .skydiveActive:
            return "Skydive 使用中"
        case .microphoneBusy:
            return "麦克风被占用"
        case .microphoneUnavailable:
            return "等待麦克风可用"
        case .paused:
            return "已暂停"
        case .error:
            return "需要处理"
        }
    }

    var errorDetail: String? {
        if case .error(let detail) = self {
            return detail
        }
        return nil
    }

    var indicatorColor: Color {
        switch self {
        case .idle, .paused:
            return .secondary
        case .listening:
            return .green
        case .speechDetected, .transcribing, .deciding:
            return .blue
        case .injecting, .skydiveActive, .microphoneBusy, .microphoneUnavailable:
            return .orange
        case .error:
            return .red
        }
    }

    var menuBarSymbolName: String {
        switch self {
        case .idle:
            return "waveform.circle"
        case .listening:
            return "waveform.circle.fill"
        case .speechDetected, .transcribing, .deciding:
            return "mic.circle.fill"
        case .injecting, .skydiveActive:
            return "bolt.circle.fill"
        case .microphoneBusy, .microphoneUnavailable:
            return "mic.slash.circle"
        case .paused:
            return "pause.circle"
        case .error:
            return "exclamationmark.triangle.fill"
        }
    }
}

extension DecisionRoute {
    func historyLabel(injected: Bool) -> String {
        switch self {
        case .triggerSkydive:
            return injected ? "已唤醒" : "已忽略"
        case .ignore:
            return "已忽略"
        case .waitMore:
            return "未说完"
        }
    }

    func historyColor(injected: Bool) -> Color {
        switch self {
        case .triggerSkydive:
            return injected ? .green : .secondary
        case .ignore:
            return .secondary
        case .waitMore:
            return .orange
        }
    }

    func previewLabel(passesThreshold: Bool) -> String {
        switch self {
        case .triggerSkydive:
            return passesThreshold ? "会唤起 Skydive" : "会忽略"
        case .ignore:
            return "会忽略"
        case .waitMore:
            return "等待继续说完"
        }
    }

    func previewColor(passesThreshold: Bool) -> Color {
        switch self {
        case .triggerSkydive:
            return passesThreshold ? .green : .secondary
        case .ignore:
            return .secondary
        case .waitMore:
            return .orange
        }
    }
}
