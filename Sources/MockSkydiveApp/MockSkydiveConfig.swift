import Carbon.HIToolbox
import Foundation

enum MockLauncherMode: String, Sendable, CaseIterable {
    case text
    case voice
    case voiceWithEditor
}

enum MockPanelFixture: String, Sendable, CaseIterable {
    case hiddenOverlays, activeOverlays, lateEditor, lateExpansion, ambiguousEditors, readOnlyEditor, unconfirmed
    case backdrop, backdropLate, backdropPartial, backdropControls, backdropUnfocused, backdropWorking, backdropAmbiguous
    case backdropUnconfirmed
    case controlsReturn, controlsReturnUnconfirmed, controlsUnknown, controlsMissing, controlsExtra, controlsUnfocused
    case controlsDisabledSend, controlsOtherSend, controlsDuplicateSend, controlsDirectSend, controlsUnconfirmed
    case controlsPassiveLeaves, controlsActiveLeaf
    case controlsHiddenLayers, controlsHiddenUnconfirmed, controlsHiddenUnknown, controlsActiveLayer
    case controlsHiddenMixed, controlsHiddenActivated, voiceFirstHidden
    case controlsAXGap, controlsLostFocus, controlsLostFocusDual, controlsScaled, controlsAuxiliaryAction
    case controlsChinese, controlsConflict, controlsInitialLoss
    case controlsSlowNotice, controlsSlowChinese, controlsSlowLate, controlsSlowUnknown, controlsSlowUnpaired
    case controlsSlowInteractive, controlsSlowConflict, controlsSlowDuplicate, controlsSlowAuxiliary
    case controlsScroll, controlsScrollNotice, controlsScrollPress, controlsScrollNested, controlsScrollOtherEditor
    case controlsScrollWrongWindow
    case controlsText, controlsTextSingle, controlsTextNotice, controlsTextChinese, controlsTextUnconfirmed
    case controlsTextUnmute, controlsTextConflict, controlsTextExtra, controlsTextWrongGroup
    case controlsIdle, controlsIdleFocused, controlsIdleTwice, controlsIdleDraft, controlsIdleNewDraft
    case controlsIdleNoKey, controlsIdleOtherFocus, controlsIdleLocked, controlsIdleRefuseFocus
    case controlsIdleFocusLost, controlsIdleBusy, controlsIdleBusyAfterFocus, controlsIdleBusyAfterWrite
    case controlsIdleActive, controlsIdleConflict, controlsIdleUnknown, controlsIdleWorking
    case controlsIdleVoice, controlsIdleVoiceFocused, controlsIdleVoiceConnecting, controlsIdleVoiceUnconfirmed
    case controlsIdleVoiceTimeout
    case controlsIdleVoiceUsage, controlsIdleVoiceUsageConflict, controlsIdleVoiceUsageUnknown
    case controlsIdleVoiceUsageContinue, controlsIdleVoiceUsageInteractive, controlsIdleVoiceUsageDefault
    case controlsIdleVoiceUsageWrongGroup, controlsIdleVoiceUsageAuxiliary, controlsIdleVoiceUsageDuplicate
    case controlsIdleVoiceUsageFocused, controlsIdleVoiceUsageDraft
    case controlsIdleVoiceUsageAndSlow
    case controlsIdleVoiceUsageResize, controlsIdleVoiceUsageResizeStuck
    case controlsIdleVoiceUsageResizeLostFocus, controlsIdleVoiceUsageResizeChanged
    case controlsIdleVoicePulse, controlsIdleVoiceThird, controlsIdleVoiceBackdrop, controlsIdleVoiceWindowGap
    case controlsIdleVoiceNoFocus, controlsIdleVoiceReadGap, controlsIdleVoiceTree, controlsIdleVoiceRemount
    case controlsIdleVoiceFocusedSwap, controlsIdleVoiceDraftSwap, controlsIdleVoiceWindowSwap
    case controlsIdleVoiceConflict, controlsIdleVoiceTakeover, controlsIdleVoiceChanged, controlsIdleVoiceDual
    case controlsIdleVoiceNoChange, controlsIdleVoiceRetry, controlsIdleVoiceInterrupted, controlsIdleVoiceReplacement
    case controlsIdleVoiceDraft, controlsIdleVoiceNewDraft, controlsIdleVoiceBlank, controlsIdleVoiceZeroWidth
    case controlsIdleVoiceOtherFocus, controlsIdleVoiceLostFocus, controlsIdleVoiceBackToText
    case controlsIdleVoiceBusy, controlsIdleVoiceBusyAfterFocus, controlsIdleVoiceBusyAfterWrite
    case controlsIdleVoicePaused, controlsIdleVoiceWrongHint, controlsIdleVoiceAutoOff
    case controlsIdleVoiceUnmute, controlsIdleVoiceUnmuteBusy, controlsIdleVoiceUnmutePaused
    case controlsIdleVoiceSystem, controlsIdleVoiceNoStream, controlsIdleVoiceFolded
    case controlsIdleLaunchText, controlsIdleLaunchUnmute, controlsIdleLaunchConnecting
    case controlsIdleShell, controlsIdleShellAction, controlsIdleShellShifted, controlsIdleShellPrompt
    case controlsIdleClose, controlsIdleCloseConflict
    case controlsIdleWake, controlsIdleWakeDraft, controlsIdleWakeBusy
    case controlsIdleShellWake, controlsIdleShellWakeNoClose, controlsIdleShellWakeTakeover, controlsIdleShellWakeDraft
    case controlsHandoff, controlsHandoffConnecting, controlsHandoffResting, controlsHandoffNoAudio, controlsHandoffToText
    case controlsHandoffNotice, controlsHandoffNoticeConflict, controlsHandoffUnknown
    case controlsHandoffCleared, controlsHandoffLostFocus, controlsHandoffReplacement, controlsHandoffDraft
    case controlsHandoffWrongGroup, controlsHandoffWrongWindow, controlsHandoffExtra, controlsHandoffConflict
    case controlsHandoffContended, controlsHandoffChangedDraft, controlsHandoffNoAuto
    case controlsFolded, controlsFoldedConflict, controlsFoldedWrongGroup, controlsFoldedNoAuto
    case controlsFoldedStaging, controlsFoldedRecreated, controlsFoldedAnimating, controlsFoldedNoFocus
    case controlsFoldedSystemCapture, controlsFoldedContended, controlsFoldedResting, controlsConnectingResting
    case controlsFoldedListening, controlsFoldedNoHelp, controlsFoldedNotice
    case controlsFoldedPairHint, controlsFoldedCircleHint
    case controlsFoldedActiveLeaf, controlsFoldedNoticeConflict, controlsFoldedOtherLabel, controlsFoldedExtra
    case controlsConnecting, controlsConnectingConflict, controlsConnectingUnknown, controlsConnectingWrongGroup
    case voiceFirst, voiceFirstDual, voiceFirstBackdrop, voiceFirstTransition
    case voiceFirstDuplicate, voiceFirstUnknown, voiceFirstDisabled, voiceFirstInteractive, voiceFirstNoAuto
    case voiceFirstPreexisting, voiceFirstDraft, voiceFirstUnfocused

    var isVoiceFirst: Bool { rawValue.hasPrefix("voiceFirst") }
    var isTextComposer: Bool { rawValue.hasPrefix("controlsText") }
    var isIdleComposer: Bool { rawValue.hasPrefix("controlsIdle") }
    var isIdleLaunch: Bool { rawValue.hasPrefix("controlsIdleLaunch") }
    var hasUsageNotice: Bool { rawValue.hasPrefix("controlsIdleVoiceUsage") }
    var resizesAfterWrite: Bool { rawValue.hasPrefix("controlsIdleVoiceUsageResize") }
    var isIdleVoice: Bool { rawValue.hasPrefix("controlsIdleVoice") || isIdleLaunch || isThin }
    var startsMuted: Bool { rawValue.hasPrefix("controlsIdleVoiceUnmute") || self == .controlsIdleLaunchUnmute }
    var isIdleClose: Bool { rawValue.hasPrefix("controlsIdleClose") }
    var isThin: Bool { isIdleClose || rawValue.hasPrefix("controlsIdleWake") || rawValue.hasPrefix("controlsIdleShellWake") }
    var isIdleShell: Bool { rawValue.hasPrefix("controlsIdleShell") }
    var isFolded: Bool { rawValue.hasPrefix("controlsFolded") }
    var isConnecting: Bool { rawValue.hasPrefix("controlsConnecting") }
    var hasRestingVoiceWindow: Bool {
        [.controlsHandoffResting, .controlsFoldedResting, .controlsConnectingResting].contains(self)
    }
    var isHandoff: Bool { rawValue.hasPrefix("controlsHandoff") || isFolded || isConnecting }
    var hasScroll: Bool { isIdleComposer || isTextComposer || isHandoff || rawValue.hasPrefix("controlsScroll") }
    var hasSlowNotice: Bool { rawValue.hasPrefix("controlsSlow") || self == .controlsScrollNotice || self == .controlsTextNotice }
    var hasVoiceControls: Bool { rawValue.hasPrefix("controls") || isVoiceFirst }
    var hasVoiceLayers: Bool { rawValue.hasPrefix("controlsHidden") || self == .controlsActiveLayer || self == .voiceFirstHidden }
    var changesFocus: Bool { [.controlsLostFocus, .controlsLostFocusDual, .controlsInitialLoss].contains(self) }
    var hasBackdrop: Bool {
        if isIdleShell || isThin || self == .controlsIdleVoiceBackdrop { return false }
        if isHandoff || isIdleComposer { return true }
        if isTextComposer { return self != .controlsTextSingle }
        if hasSlowNotice || hasScroll { return false }
        if self == .controlsHiddenMixed || self == .controlsInitialLoss { return true }
        if hasVoiceLayers || changesFocus || [.controlsAXGap, .controlsScaled, .controlsAuxiliaryAction,
                                                .controlsChinese, .controlsConflict].contains(self) {
            return false
        }
        if isVoiceFirst { return self == .voiceFirstBackdrop }
        return rawValue.hasPrefix("backdrop") || (hasVoiceControls && self != .controlsPassiveLeaves && self != .controlsActiveLeaf)
    }
}

struct MockHotKeySpec: Sendable, Equatable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let displayLabel: String

    static let controlSpace = MockHotKeySpec(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(controlKey),
        displayLabel: "Control + Space"
    )

    static let optionSpace = MockHotKeySpec(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(optionKey),
        displayLabel: "Option + Space"
    )

    static let commandShiftK = MockHotKeySpec(
        keyCode: UInt32(kVK_ANSI_K),
        carbonModifiers: UInt32(cmdKey | shiftKey),
        displayLabel: "Command + Shift + K"
    )

    static let stopShortcut = MockHotKeySpec(
        keyCode: UInt32(kVK_ANSI_Period),
        carbonModifiers: UInt32(cmdKey | shiftKey),
        displayLabel: "Command + Shift + Period"
    )

    static func parse(_ raw: String) -> MockHotKeySpec? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "none", "disabled", "off":
            return nil
        case "opt+space", "option+space", "alt+space":
            return .optionSpace
        case "cmd+shift+k", "command+shift+k":
            return .commandShiftK
        default:
            return .controlSpace
        }
    }
}

struct MockSkydiveConfig: Sendable {
    static let minUTF8Bytes = 1
    static let maxUTF8Bytes = 8192

    let startMode: MockLauncherMode
    let logFileURL: URL
    let workDurationSeconds: TimeInterval
    let wakeHotKey: MockHotKeySpec?
    let showOnLaunch: Bool
    let fixture: MockPanelFixture?

    static var defaultLogFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/AlwaysDive/mock-skydive-events.jsonl")
    }

    static func parse(arguments: [String] = CommandLine.arguments) -> MockSkydiveConfig {
        var startMode: MockLauncherMode = .voice
        var logFileURL = defaultLogFileURL
        var workDurationSeconds: TimeInterval = 2.0
        var wakeHotKey: MockHotKeySpec? = .controlSpace
        var showOnLaunch = false
        var fixture: MockPanelFixture?

        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--start-mode":
                if index + 1 < arguments.count {
                    index += 1
                    if let parsed = MockLauncherMode.allCases.first(where: {
                        $0.rawValue.lowercased() == arguments[index].lowercased()
                    }) {
                        startMode = parsed
                    }
                }
            case "--log-file":
                if index + 1 < arguments.count {
                    index += 1
                    let expanded = (arguments[index] as NSString).expandingTildeInPath
                    logFileURL = URL(fileURLWithPath: expanded)
                }
            case "--work-duration":
                if index + 1 < arguments.count {
                    index += 1
                    if let seconds = Double(arguments[index]), seconds >= 0.1, seconds <= 60.0 {
                        workDurationSeconds = seconds
                    }
                }
            case "--hotkey":
                if index + 1 < arguments.count {
                    index += 1
                    wakeHotKey = MockHotKeySpec.parse(arguments[index])
                }
            case "--show":
                showOnLaunch = true
            case "--fixture":
                guard index + 1 < arguments.count,
                      let parsed = MockPanelFixture(rawValue: arguments[index + 1]) else {
                    fputs("Missing or invalid mock fixture\n", stderr)
                    exit(2)
                }
                index += 1
                fixture = parsed
            case "--help", "-h":
                printUsageAndExit()
            default:
                break
            }
            index += 1
        }

        return MockSkydiveConfig(
            startMode: startMode,
            logFileURL: logFileURL,
            workDurationSeconds: workDurationSeconds,
            wakeHotKey: wakeHotKey,
            showOnLaunch: showOnLaunch,
            fixture: fixture
        )
    }

    static func validateSubmission(_ raw: String) -> Result<String, MockSubmissionError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let byteCount = trimmed.utf8.count
        guard byteCount >= minUTF8Bytes else {
            return .failure(.empty)
        }
        guard byteCount <= maxUTF8Bytes else {
            return .failure(.exceedsMaxBytes(actual: byteCount, limit: maxUTF8Bytes))
        }
        return .success(trimmed)
    }

    private static func printUsageAndExit() -> Never {
        let help = """
        MockSkydiveApp - Zero-quota Skydive target simulator for AlwaysDive E2E testing
        Usage: MockSkydiveApp [options]
          --start-mode <voice|text|voiceWithEditor>  Initial launcher mode (default: voice)
          --log-file <path>               JSONL event output path
          --work-duration <seconds>       Simulated working overlay duration (default: 2.0)
          --hotkey <ctrl+space|opt+space|cmd+shift+k|none>
                                          Global Carbon hotkey (default: ctrl+space)
          --show                          Show launcher panel immediately on startup
          --fixture <name>                \(MockPanelFixture.allCases.map(\.rawValue).joined(separator: ", "))
          --help                          Show this message
        """
        print(help)
        exit(0)
    }
}

enum MockSubmissionError: Error, LocalizedError, Sendable {
    case empty
    case exceedsMaxBytes(actual: Int, limit: Int)

    var errorDescription: String? {
        switch self {
        case .empty:
            return "Skydive input must contain 1 to 8192 UTF-8 bytes."
        case .exceedsMaxBytes(let actual, let limit):
            return "Skydive input exceeds \(limit) UTF-8 bytes (got \(actual))."
        }
    }
}
