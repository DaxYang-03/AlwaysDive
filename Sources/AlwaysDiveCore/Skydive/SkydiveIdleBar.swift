import CoreGraphics
import Foundation

/// A microphone action is only valid on a recognized, blank, idle composer.
enum SkydiveIdleBar {
    static let unavailable = SkydiveBridgeError.injectionFailed("无法确认是空闲文字条，请检查 Skydive，未发送")
    static let revealFailed = SkydiveBridgeError.injectionFailed("文字条未显示可用的输入框，未发送")
    static let voiceTimeout = SkydiveBridgeError.injectionFailed("Skydive 语音连接超时，未发送。请检查麦克风权限和连接")
    static let voicePending = SkydiveBridgeError.injectionFailed("语音未接通，请检查 Skydive 的麦克风权限或连接，未发送")
    static let voiceChanged = SkydiveBridgeError.injectionFailed("语音面板或输入框已变化，未发送")
    static let focusUnavailable = SkydiveBridgeError.injectionFailed("语音已接通，但输入框未取得焦点，未发送")
    static let draft = SkydiveBridgeError.injectionFailed("输入框仍有内容或空行，请清空或收起后再试")

    static let otherWindow = SkydiveBridgeError.injectionFailed("已切换到其他窗口，未发送")
    static let userControl = SkydiveBridgeError.injectionFailed("检测到用户操作或焦点转移，未发送")
    static let taskActive = SkydiveBridgeError.injectionFailed("Skydive 有活动任务或待确认操作，未发送")
    static let outputActive = SkydiveBridgeError.injectionFailed("Skydive 正在播放音频，未发送")
    static let unknownButton = SkydiveBridgeError.injectionFailed("无法确认语音面板上的按钮，未发送")
    static let unknownAction = SkydiveBridgeError.injectionFailed("语音面板出现其他交互控件，未发送")
    static let controlConflict = SkydiveBridgeError.injectionFailed("语音按钮的操作标签不一致，未发送")

    /// Anonymous observations only. No AX value, process ID, or command text.
    enum Wait: String, CaseIterable, Error {
        case window, auxiliary, backdrop, editor, remounted, controls, focus, reading, preflight, stability

        var name: String {
            switch self {
            case .window: "原窗口"
            case .auxiliary: "浮层"
            case .backdrop: "背景窗口"
            case .editor: "输入框"
            case .remounted: "输入框重建"
            case .controls: "语音控件"
            case .focus: "焦点"
            case .reading: "空框校验"
            case .preflight: "写入前复核"
            case .stability: "语音状态"
            }
        }
    }

    static func waitTimeout(_ last: Wait, history: Set<Wait>) -> SkydiveBridgeError {
        let other = Wait.allCases.filter { history.contains($0) && $0 != last && $0 != .stability }
        let detail = other.isEmpty ? "" : "（期间还在等待" + other.map(\.name).joined(separator: "、") + "）"
        return .injectionFailed("等待 Skydive " + last.name + "稳定超时，未发送" + detail)
    }

    static func canRebind(
        sameWindow: Bool, originalInTree: Bool, userIntervened: Bool, speaking: Bool, expanded: Bool
    ) -> Bool {
        sameWindow && !originalInTree && !userIntervened && (speaking || expanded)
    }

    /// Ignore pointer motion. A physical key or button press during handoff
    /// invalidates it, even if focus eventually moves back to the same editor.
    struct Interaction {
        private static var inputCounts: [UInt32] {
            [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].map {
                CGEventSource.counterForEventType(.hidSystemState, eventType: $0)
            }
        }
        private let original = Self.inputCounts

        var interrupted: Bool { original != Self.inputCounts }

        func check() throws {
            try Task.checkCancellation()
            if interrupted { throw userControl }
        }
    }

    static func matchesPlaceholder(_ value: String?) -> Bool {
        guard let value else { return false }
        return ["control computer", "控制电脑", "控制计算机", "控制電腦"]
            .contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func isHideLabel(_ label: String) -> Bool {
        label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "stop and hide composer"
    }

    static func isHideButton(description: String?, help: String?, otherLabels: [String]) -> Bool {
        guard let description, let help, isHideLabel(description), isHideLabel(help) else { return false }
        return otherLabels.allSatisfy { $0.isEmpty || isHideLabel($0) }
    }

    static func requireEmpty(value: String?, count: Int?, placeholder: String?) throws {
        guard matchesPlaceholder(placeholder) else { throw unavailable }
        if let value, !value.isEmpty { throw draft }
        if let count, count > 0 { throw draft }
        guard value == "", count == 0 else { throw unavailable }
    }

    /// A resting, unmounted composer has no text attributes. Its shape
    /// identifies a window for inspection, never an empty editor for writing.
    struct Surface: Equatable {
        let pid: pid_t
        let windowID: CGWindowID
        let auxiliaryID: CGWindowID
        let frame: CGRect
        let auxiliary: CGRect
        let bar: CGRect
        var center: CGPoint { .init(x: bar.midX, y: bar.midY) }

        init?(pid: pid_t, visible: SkydiveStateMonitor.VisibleWindows,
              frame: CGRect, auxiliary: CGRect, bar: CGRect) {
            guard pid > 0, visible.querySucceeded, visible.launcherFrames.count == 2,
                  visible.snapshot == .init(hasOnscreenLauncherLayer: true), visible.working.isEmpty,
                  let primary = visible.launcherID(matching: frame),
                  let companion = visible.launcherID(matching: auxiliary), primary != companion,
                  Self.matchesSize(frame.size, width: 509, height: 116),
                  // The auxiliary window may be clipped at the display edge.
                  auxiliary.width < frame.width, auxiliary.width > bar.width, auxiliary.height > frame.height,
                  Self.matchesSize(bar.size, width: 240, height: 36), frame.contains(bar),
                  abs(frame.midX - bar.midX) < 3, abs(frame.midY - bar.midY) < 3
            else { return nil }
            self.pid = pid
            windowID = primary
            auxiliaryID = companion
            self.frame = frame
            self.auxiliary = auxiliary
            self.bar = bar
        }

        static func matchesSize(_ size: CGSize, width: CGFloat, height: CGFloat) -> Bool {
            abs(size.width - width) <= 1 && abs(size.height - height) <= 1
        }

        func matches(_ other: Self) -> Bool { self == other }
    }

    /// A request to start speaking is not proof of connection. Once the
    /// microphone is active, a return to text must not reuse that permission.
    struct Connection {
        private var firstSpeaking: ContinuousClock.Instant?
        private var sawConnection = false
        private var sawSpeaking = false
        private var acquiredFocus = false

        mutating func interruptStability() {
            firstSpeaking = nil
        }

        /// Only after independently proving this is a replacement inside
        /// the very same composer. Never let a reset authorize a mode change.
        mutating func remounted() {
            interruptStability()
            acquiredFocus = false
        }

        mutating func ready(
            _ mode: SkydiveFocusedReturn.Mode, focused: Bool?, now: ContinuousClock.Instant
        ) throws -> Bool {
            guard mode == .speaking else {
                if sawSpeaking || (sawConnection && mode != .connecting) { throw voiceChanged }
                if mode == .connecting { sawConnection = true }
                return false
            }
            sawSpeaking = true
            if acquiredFocus && focused == false { throw voiceChanged }
            if focused == true { acquiredFocus = true }
            guard focused != nil else { firstSpeaking = nil; return false }
            guard let firstSpeaking else { self.firstSpeaking = now; return false }
            return firstSpeaking.duration(to: now) >= .milliseconds(100)
        }
    }

}
