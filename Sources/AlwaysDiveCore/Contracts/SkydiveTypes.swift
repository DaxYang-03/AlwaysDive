import Foundation

/// Target mode distinguishing real ChatGPT Skydive from the standalone mock test harness.
public enum SkydiveTargetMode: String, Sendable, Codable, CaseIterable, Equatable, Hashable {
    case real
    case mock

    public var defaultBundleIdentifier: String {
        switch self {
        case .real:
            return "com.openai.sky.dive"
        case .mock:
            return "com.alwaysdive.mockskydive"
        }
    }
}

/// Fused lifecycle state of Skydive observed via zero-privilege macOS APIs.
public enum SkydiveState: String, Sendable, Codable, CaseIterable, Equatable, Hashable {
    case notInstalled
    case notRunning
    case closed
    case visible
    case working

    public var isActiveSession: Bool {
        self == .visible || self == .working
    }
}

/// Diagnostic snapshot of Skydive installation, settings, permissions, and audio state.
public struct SkydiveDiagnostics: Sendable, Codable, Equatable, Hashable {
    public let isInstalled: Bool
    public let appPath: String?
    public let pid: Int32?
    public let launcherInputSetting: String?
    public let opensWithVoiceSetting: Bool?
    public let onboardingStep: String?
    public let accessibilityGranted: Bool
    public let microphoneGranted: Bool
    public let coreAudioInputActive: Bool
    public let coreAudioOutputActive: Bool
    public let bundleIdentifier: String
    public let state: SkydiveState

    public init(
        isInstalled: Bool,
        appPath: String? = nil,
        pid: Int32? = nil,
        launcherInputSetting: String? = nil,
        opensWithVoiceSetting: Bool? = nil,
        onboardingStep: String? = nil,
        accessibilityGranted: Bool,
        microphoneGranted: Bool,
        coreAudioInputActive: Bool = false,
        coreAudioOutputActive: Bool = false,
        bundleIdentifier: String = "com.openai.sky.dive",
        state: SkydiveState = .notInstalled
    ) {
        self.isInstalled = isInstalled
        self.appPath = appPath
        self.pid = pid
        self.launcherInputSetting = launcherInputSetting
        self.opensWithVoiceSetting = opensWithVoiceSetting
        self.onboardingStep = onboardingStep
        self.accessibilityGranted = accessibilityGranted
        self.microphoneGranted = microphoneGranted
        self.coreAudioInputActive = coreAudioInputActive
        self.coreAudioOutputActive = coreAudioOutputActive
        self.bundleIdentifier = bundleIdentifier
        self.state = state
    }

    /// True if Skydive currently defaults to voice input and may open a WebRTC mic stream on wake.
    public var recommendsTextModeSwitch: Bool {
        Self.prefersVoice(launcherInputSetting, legacy: opensWithVoiceSetting)
    }

    static func prefersVoice(_ launcherInput: String?, legacy: Bool?) -> Bool {
        // Current Skydive persists a three-way choice. The old Boolean is
        // only relevant to installations without a launcherInput key.
        guard let launcherInput else { return legacy == true }
        return ["voice", "voicewitheditor"].contains(launcherInput.lowercased())
    }
}

/// Optional, per-operation progress reporting. Contains no input or identifiers.
public enum SkydiveDeliveryStage: String, Codable, Sendable {
    case preparing, waitingForLauncher, inspectingEditor, expanding, focusingEditor
    case preparingVoice, voiceStopRequested, typingReady, speakRequested, voiceConnected
    case checkingWrite, written, assessingSubmission, checkingSubmit, submissionRejected
    case pressRequested, returnRequested, submitted, confirmed, unconfirmed
}

/// Closed set of diagnostic codes. Never attach the prompt, a control's
/// title, user data, a process ID or window coordinates to a failure.
public enum SkydiveSubmissionBlock: String, Error, Codable, Sendable {
    case existingSession, compatibilityWrite, unstableText, unreadableText, changedText
    case inaccessibleFocus, lostFocus, wrongFocusedEditor, wrongFocusedWindow, wrongOwner, wrongAncestor
    case targetChanged, windowHidden, editorHidden, editorDisabled, editorNotWritable, editorMissing
    case windowUnavailable, ambiguousWindow, multipleEditors, incompleteTree, activeSession, targetOutput
    case defaultButton, confirmAction, otherWindowAction, unknownAction, unknownButton, ambiguousVoiceControls
    case conflictingLabels
    case sendMissing, sendDisabled, sendAmbiguous, sendChanged, eventUnavailable, microphoneBusy, microphoneUnknown

    var detail: String {
        switch self {
        case .existingSession: "已有面板无发送按钮"
        case .compatibilityWrite: "兼容输入后无发送按钮"
        case .unstableText: "输入内容尚未稳定"
        case .unreadableText: "无法核实输入框内容"
        case .changedText: "输入内容已变化"
        case .inaccessibleFocus: "无法确认输入焦点"
        case .lostFocus: "输入框已失焦"
        case .wrongFocusedEditor: "焦点已转移到其他控件"
        case .wrongFocusedWindow: "焦点已转移到其他窗口"
        case .wrongOwner, .wrongAncestor: "输入框不属于原窗口"
        case .targetChanged: "Skydive 目标已变化"
        case .windowHidden, .editorHidden: "输入窗口已隐藏"
        case .editorDisabled, .editorNotWritable: "输入框已不可用"
        case .editorMissing: "原输入框已消失"
        case .windowUnavailable, .ambiguousWindow: "无法确认唯一的输入窗口"
        case .multipleEditors: "检测到多个输入框"
        case .incompleteTree: "无法完整读取发送控件"
        case .activeSession: "Skydive 正在执行其他操作"
        case .targetOutput: "Skydive 正在播放音频"
        case .defaultButton, .confirmAction: "回车可能触发其他确认操作"
        case .otherWindowAction: "其他窗口存在可操作控件"
        case .unknownAction, .unknownButton: "存在无法确认用途的控件"
        case .ambiguousVoiceControls: "无法确认当前语音面板"
        case .conflictingLabels: "控件的操作标签互相冲突"
        case .sendMissing: "未找到发送按钮"
        case .sendDisabled: "发送按钮已禁用"
        case .sendAmbiguous: "检测到多个发送按钮"
        case .sendChanged: "发送按钮已变化"
        case .eventUnavailable: "无法向 Skydive 发送定向回车"
        case .microphoneBusy: "其他应用正在使用麦克风"
        case .microphoneUnknown: "无法确认麦克风是否空闲"
        }
    }
}

/// Read-only AX metadata. No command, draft, title, process identifier or
/// screen coordinates are collected in this report.
public struct SkydiveEditorDiagnostics: Sendable, Codable, Equatable {
    public enum Status: String, Sendable, Codable {
        case accessibilityDenied, notRunning, workingOverlay, noLauncher, noMatchingWindow
        case mountingBackdrop, noEditor, ambiguousEditor, incompleteTree, editorChanged, notWritable, ready
    }

    public internal(set) var status: Status = .notRunning
    public internal(set) var launcherFrameCount = 0
    public internal(set) var hasLauncherLayer = false
    public internal(set) var workingLayerCount = 0
    public internal(set) var hiddenWorkingLayerCount = 0
    public internal(set) var backdropLayerCount = 0
    public internal(set) var backdropCoversDisplay: Bool?
    public internal(set) var backdropIsDialog: Bool?
    public internal(set) var backdropFocused: Bool?
    public internal(set) var backdropChildCountStatus: Int32?
    public internal(set) var backdropChildrenStatus: Int32?
    public internal(set) var backdropChildCount: Int?
    public internal(set) var backdropVerified = false
    public internal(set) var targetHasOutput: Bool?
    public internal(set) var launcherWindowsVerified = false
    public internal(set) var axWindowCount = 0
    public internal(set) var matchingWindowCount = 0
    public internal(set) var textAreaCount = 0
    public internal(set) var usableTextAreaCount = 0
    public internal(set) var expandButtonCount = 0
    public internal(set) var pairedVoiceExpand: Bool?
    public internal(set) var sendButtonCount = 0
    public internal(set) var submissionBlock: SkydiveSubmissionBlock?
    public internal(set) var submissionMethod: SkydiveSubmissionMethod?
    /// Fixed stage names only. No AX values or application-provided strings.
    public internal(set) var voiceTransitions: [String]?
    public internal(set) var ownerStatus: Int32?
    public internal(set) var ownerMatches: Bool?
    public internal(set) var ancestorMatches: Bool?
    public internal(set) var focused: Bool?
    public internal(set) var supportsCharacterCount: Bool?
    public internal(set) var selectedTextStatus: Int32?
    public internal(set) var selectedTextWritable: Bool?
    public internal(set) var valueStatus: Int32?
    public internal(set) var valueWritable: Bool?
}

/// Bitmask constants matching CoreGraphics CGEventFlags for keyboard shortcuts.
public enum SkydiveModifierFlags {
    public static let shift: UInt64 = 0x0002_0000
    public static let control: UInt64 = 0x0004_0000
    public static let option: UInt64 = 0x0008_0000
    public static let command: UInt64 = 0x0010_0000
}

/// Configurable global keyboard shortcut used to wake, switch, or stop Skydive.
public struct SkydiveWakeShortcut: Sendable, Codable, Equatable, Hashable {
    public var keyCode: UInt16
    public var modifiers: UInt64
    public var displayLabel: String

    public init(keyCode: UInt16, modifiers: UInt64, displayLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.displayLabel = displayLabel
    }

    public static let defaultControlSpace = SkydiveWakeShortcut(
        keyCode: 49,
        modifiers: SkydiveModifierFlags.control,
        displayLabel: "Control + Space"
    )

    public static let switchToTextCommandD = SkydiveWakeShortcut(
        keyCode: 2,
        modifiers: SkydiveModifierFlags.command,
        displayLabel: "Command + D"
    )

    public static let stopCommandShiftPeriod = SkydiveWakeShortcut(
        keyCode: 47,
        modifiers: SkydiveModifierFlags.command | SkydiveModifierFlags.shift,
        displayLabel: "Command + Shift + Period"
    )
}

/// Records how the text reached the editor, without retaining the command.
public enum SkydiveDeliveryMethod: String, Sendable, Codable, Hashable {
    case axSelectedText
    case axValue
    case targetedUnicode
}

public enum SkydiveSubmissionMethod: String, Sendable, Codable, Hashable {
    case axPress
    case targetedReturn
}

/// Outcome of waking Skydive and injecting a transcribed command.
public struct SkydiveInjectionResult: Sendable, Codable, Equatable, Hashable {
    public let succeeded: Bool
    public let latencyMs: Double
    public let switchedFromVoiceMode: Bool
    public let verificationPassed: Bool
    public let errorMessage: String?
    public let injectedByteCount: Int
    public let deliveryMethod: SkydiveDeliveryMethod?
    public let submissionMethod: SkydiveSubmissionMethod?

    public init(
        succeeded: Bool,
        latencyMs: Double,
        switchedFromVoiceMode: Bool = false,
        verificationPassed: Bool = false,
        errorMessage: String? = nil,
        injectedByteCount: Int = 0,
        deliveryMethod: SkydiveDeliveryMethod? = nil,
        submissionMethod: SkydiveSubmissionMethod? = nil
    ) {
        self.succeeded = succeeded
        self.latencyMs = latencyMs
        self.switchedFromVoiceMode = switchedFromVoiceMode
        self.verificationPassed = verificationPassed
        self.errorMessage = errorMessage
        self.injectedByteCount = injectedByteCount
        self.deliveryMethod = deliveryMethod
        self.submissionMethod = submissionMethod
    }
}

/// Configuration for the Skydive state monitor and command injector.
public struct SkydiveBridgeConfig: Sendable, Codable, Equatable, Hashable {
    public var targetMode: SkydiveTargetMode
    public var bundleIdentifier: String
    public var wakeShortcut: SkydiveWakeShortcut
    /// Retained for compatibility. Voice input is expanded via its native button.
    public var switchToTextShortcut: SkydiveWakeShortcut
    public var stopShortcut: SkydiveWakeShortcut
    public var wakePollIntervalMs: Int
    public var wakeTimeoutMs: Int
    public var voiceSwitchTimeoutMs: Int
    public var autoSwitchFromVoiceMode: Bool
    // Retained for configuration compatibility. Command delivery never accesses the clipboard.
    public var restoreClipboardAfterInjection: Bool
    public var clipboardRestoreDelayMs: Int
    public var maxUTF8Bytes: Int
    /// Legacy configuration only. Listening no longer waits for the launcher to close.
    public var cooldownAfterClosedSeconds: TimeInterval
    public var autoStopIdleSeconds: TimeInterval?
    public var allowReopenFallback: Bool
    /// Missing in older configurations. Never infer consent to start audio
    /// from the existing automatic text-mode switch.
    public var voiceWithEditor: Bool?

    public var prefersVoiceWithEditor: Bool {
        autoSwitchFromVoiceMode && voiceWithEditor == true
    }

    public init(
        targetMode: SkydiveTargetMode = .real,
        bundleIdentifier: String? = nil,
        wakeShortcut: SkydiveWakeShortcut = .defaultControlSpace,
        switchToTextShortcut: SkydiveWakeShortcut = .switchToTextCommandD,
        stopShortcut: SkydiveWakeShortcut = .stopCommandShiftPeriod,
        wakePollIntervalMs: Int = 15,
        wakeTimeoutMs: Int = 1500,
        voiceSwitchTimeoutMs: Int = 600,
        autoSwitchFromVoiceMode: Bool = true,
        restoreClipboardAfterInjection: Bool = true,
        clipboardRestoreDelayMs: Int = 150,
        maxUTF8Bytes: Int = 8192,
        cooldownAfterClosedSeconds: TimeInterval = 1.5,
        autoStopIdleSeconds: TimeInterval? = nil,
        allowReopenFallback: Bool = true,
        voiceWithEditor: Bool? = nil
    ) {
        self.targetMode = targetMode
        self.bundleIdentifier = bundleIdentifier ?? targetMode.defaultBundleIdentifier
        self.wakeShortcut = wakeShortcut
        self.switchToTextShortcut = switchToTextShortcut
        self.stopShortcut = stopShortcut
        self.wakePollIntervalMs = wakePollIntervalMs
        self.wakeTimeoutMs = wakeTimeoutMs
        self.voiceSwitchTimeoutMs = voiceSwitchTimeoutMs
        self.autoSwitchFromVoiceMode = autoSwitchFromVoiceMode
        self.restoreClipboardAfterInjection = restoreClipboardAfterInjection
        self.clipboardRestoreDelayMs = clipboardRestoreDelayMs
        self.maxUTF8Bytes = maxUTF8Bytes
        self.cooldownAfterClosedSeconds = cooldownAfterClosedSeconds
        self.autoStopIdleSeconds = autoStopIdleSeconds
        self.allowReopenFallback = allowReopenFallback
        self.voiceWithEditor = voiceWithEditor
    }
}

/// Errors thrown by Skydive wake and injection operations.
public enum SkydiveBridgeError: Error, LocalizedError, Sendable, Equatable {
    case notInstalled(bundleIdentifier: String)
    case notRunning(bundleIdentifier: String)
    case notClosed(current: SkydiveState)
    case accessibilityNotGranted
    case wakeTimedOut
    case textAreaNotFound
    case expansionDisabled
    case expansionAmbiguous
    case editorAmbiguous
    case editorChanged
    case editorUnreadable
    case editorNotWritable
    case emptyCommand
    case injectionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "未找到 Skydive"
        case .notRunning:
            return "Skydive 未运行"
        case .notClosed:
            return "Skydive 正在使用，已跳过"
        case .accessibilityNotGranted:
            return "请开启辅助功能权限"
        case .wakeTimedOut:
            return "唤起超时，请检查 Skydive 快捷键"
        case .textAreaNotFound:
            return "Skydive 未显示输入框，未发送"
        case .expansionDisabled:
            return "已关闭自动设置输入模式，无法展开语音面板，未发送"
        case .expansionAmbiguous:
            return "无法确认唯一的语音展开按钮，未发送"
        case .editorAmbiguous:
            return "Skydive 有多个输入框，未发送"
        case .editorChanged:
            return "Skydive 输入框正在切换，未发送"
        case .editorUnreadable:
            return "无法读取 Skydive 输入框状态，未发送"
        case .editorNotWritable:
            return "Skydive 输入框不支持写入，未发送"
        case .emptyCommand:
            return "指令为空，未发送"
        case .injectionFailed(let detail):
            return detail
        }
    }
}

/// Bridge controlling Skydive (real or mock target) via public macOS APIs.
public protocol SkydiveBridgeProtocol: Sendable {
    func detectState() async -> SkydiveState
    func diagnostics() async -> SkydiveDiagnostics
    func wake() async throws
    func injectCommand(_ text: String) async throws -> SkydiveInjectionResult
    func stopSession() async throws
}
