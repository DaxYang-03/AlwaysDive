import ApplicationServices
import CoreGraphics
import Foundation

/// All state belongs to one command, before its first attempted text write.
/// The WindowServer identity is immutable. Only one AX reference at a time
/// may be replaced, with independent proof of the other one's continuity.
struct SkydiveVoiceTransition {
    typealias AX = SkydiveAccessibilityHelper
    typealias Wait = SkydiveIdleBar.Wait

    enum Step {
        case wait(Wait)
        case expand(AX.ExpansionTarget)
        case focus(AX.Editor)
        case send(AX.Editor)
    }

    private let original: AX.Editor
    private var pinned: AX.Editor
    private var connection = SkydiveIdleBar.Connection()
    private var pair: AX.ExpansionTarget?
    private var firstPair = ContinuousClock.now
    private var sawSpeaking = false
    private var focused = false
    private var waitingForConnection = false
    private var lastWait: Wait?
    private var history: Set<Wait> = []
    private(set) var didExpand: Bool
    private(set) var requestedFocus = false
    private(set) var mayRecoverTimeout = true

    init(original: AX.Editor, expanded: Bool) {
        self.original = original
        pinned = original
        didExpand = expanded
    }

    var transitions: [String] {
        Wait.allCases.filter(history.contains).map(\.rawValue)
    }

    mutating func attemptedFocus() { requestedFocus = true }
    mutating func attemptedExpansion() {
        didExpand = true
        pair = nil
        connection.remounted()
        focused = false
    }

    mutating func interrupted(_ issue: Wait) {
        lastWait = issue
        if issue != .stability {
            history.insert(issue)
            connection.interruptStability()
            pair = nil
        }
    }

    var timeout: SkydiveBridgeError {
        if waitingForConnection { return SkydiveIdleBar.voiceTimeout }
        if let lastWait, lastWait != .stability || sawSpeaking {
            if lastWait == .focus && history == [.focus] { return SkydiveIdleBar.focusUnavailable }
            return SkydiveIdleBar.waitTimeout(lastWait, history: history)
        }
        return SkydiveIdleBar.voicePending
    }

    static func reject(
        _ block: SkydiveSubmissionBlock?, report: SkydiveEditorDiagnostics? = nil,
        observer: RealSkydiveBridge.DeliveryObserver? = nil
    ) throws {
        if let block, [.unknownAction, .unknownButton, .conflictingLabels].contains(block), let observer {
            var rejected = report ?? SkydiveEditorDiagnostics()
            rejected.submissionBlock = block
            observer(.inspectingEditor, rejected)
        }
        switch block {
        case .targetOutput: throw SkydiveIdleBar.outputActive
        case .multipleEditors: throw SkydiveBridgeError.editorAmbiguous
        case .wrongFocusedWindow, .wrongOwner, .wrongAncestor: throw SkydiveIdleBar.otherWindow
        case .wrongFocusedEditor, .lostFocus: throw SkydiveIdleBar.userControl
        case .activeSession, .defaultButton, .confirmAction, .otherWindowAction: throw SkydiveIdleBar.taskActive
        case .unknownAction: throw SkydiveIdleBar.unknownAction
        case .unknownButton: throw SkydiveIdleBar.unknownButton
        case .conflictingLabels: throw SkydiveIdleBar.controlConflict
        default: break
        }
    }

    static func canRebindWindow(
        sameNumber: Bool, oldWindowGone: Bool, sameField: Bool, completeOwner: Bool, inputObserved: Bool
    ) -> Bool {
        sameNumber && oldWindowGone && sameField && completeOwner && !inputObserved
    }

    static func checkActivity(
        visible: SkydiveStateMonitor.VisibleWindows, report: SkydiveEditorDiagnostics,
        unsafeVoiceControls: Bool
    ) throws {
        if report.targetHasOutput == true { throw SkydiveIdleBar.outputActive }
        if visible.working.contains(where: { $0.layer != 102 }) || visible.working.count > 1
            || unsafeVoiceControls || report.backdropFocused == true || (report.backdropChildCount ?? 0) > 0
            || report.backdropCoversDisplay == false || report.backdropIsDialog == false {
            throw SkydiveIdleBar.taskActive
        }
    }

    mutating func observe(
        _ panel: AX.LauncherInspection, visible: SkydiveStateMonitor.VisibleWindows,
        activity: CoreAudioInputActivity, interaction: SkydiveIdleBar.Interaction,
        observer: RealSkydiveBridge.DeliveryObserver? = nil
    ) throws -> Step {
        waitingForConnection = false
        try interaction.check()
        if activity != .idle { mayRecoverTimeout = false }
        if activity == .busy || activity == .unavailable { try activity.requireAvailableForDelivery() }
        guard visible.querySucceeded, let windowID = original.windowID else { return .wait(.window) }

        // A working overlay, competing input, or a user action is final.
        // A temporary extra launcher/auxiliary surface is never a target.
        try Self.checkActivity(visible: visible, report: panel.report, unsafeVoiceControls: panel.unsafeVoiceControls)
        if panel.report.textAreaCount > 1 { throw SkydiveBridgeError.editorAmbiguous }
        var focus: Bool?
        if let candidate = panel.pendingEditor {
            if let id = candidate.windowID, id != windowID { throw SkydiveIdleBar.otherWindow }
            guard CFEqual(candidate.window, pinned.window) || CFEqual(candidate.element, pinned.element)
            else { throw SkydiveIdleBar.otherWindow }
            focus = try candidate.voiceFocus()
            if focused, focus == false, CFEqual(candidate.element, pinned.element) {
                throw SkydiveIdleBar.userControl
            }
            try candidate.checkVoiceEmpty(requireReadable: panel.editor != nil)
        }
        guard visible.launcherIDs.contains(windowID) else { return .wait(.window) }
        guard !visible.snapshot.hasOnscreenAuxiliaryPanel, visible.launcherFrames.count <= 2 else {
            return .wait(.auxiliary)
        }
        guard panel.report.launcherWindowsVerified else { return .wait(.window) }
        if !visible.working.isEmpty {
            guard let id = panel.overlay.backdropID, panel.report.hasSoleEmptyBackdrop,
                  id == visible.working.first?.id else { return .wait(.backdrop) }
        } else if panel.overlay != .clear { return .wait(.backdrop) }

        // Never use the first of two interchangeable-looking buttons. A new
        // paired scan must point to the original verified composer window.
        if let target = panel.expansion, target.paired, !didExpand,
           target.windowID == windowID, CFEqual(pinned.window, target.window) {
            if let pair, pair.matches(target) {
                if firstPair.duration(to: .now) >= .milliseconds(100) { return .expand(target) }
            } else {
                firstPair = .now
                connection.interruptStability()
            }
            pair = target
            return .wait(.stability)
        }
        pair = nil
        try Self.reject(panel.report.submissionBlock, report: panel.report, observer: observer)
        guard let editor = panel.editor else { return .wait(.editor) }
        guard let currentID = editor.windowID else { return .wait(.window) }
        guard currentID == windowID else { throw SkydiveIdleBar.otherWindow }
        guard let mode = panel.composerMode else { return .wait(.controls) }
        let sameElement = CFEqual(editor.element, pinned.element)
        if !CFEqual(editor.window, pinned.window) {
            // A different AX export is not sufficient. An explicit focus
            // loss on the surviving editor still vetoes the handoff.
            guard mode == .speaking else {
                if sawSpeaking { throw SkydiveIdleBar.voiceChanged }
                return .wait(.window)
            }
            // Don't adopt a new AX window during the gap without a key
            // window. voiceFocus() already rejected a different responder.
            guard focus != nil else { return .wait(.focus) }
            guard Self.canRebindWindow(
                sameNumber: currentID == windowID,
                oldWindowGone: editor.replacesInvalidWindow(of: pinned),
                sameField: sameElement, completeOwner: panel.report.hasVerifiedTextEditor,
                inputObserved: interaction.interrupted
            ) else { throw SkydiveIdleBar.otherWindow }
            history.insert(.window)
            connection.interruptStability()
        } else if !sameElement {
            // A complete AX traversal with exactly one text area proves the
            // previous field is no longer an eligible field in this tree.
            try pinned.checkVoiceEmpty(requireReadable: false)
            guard SkydiveIdleBar.canRebind(
                sameWindow: editor.windowID == windowID && CFEqual(editor.window, pinned.window),
                originalInTree: panel.report.textAreaCount != 1 || !panel.report.hasVerifiedTextEditor,
                userIntervened: interaction.interrupted, speaking: mode == .speaking, expanded: didExpand
            ) else { return .wait(.remounted) }
            mayRecoverTimeout = false
            connection.remounted()
            focused = false
            history.insert(.remounted)
        } else if pinned.backdropID != editor.backdropID {
            history.insert(.backdrop)
            connection.interruptStability()
        }
        pinned = editor
        if focus == true { focused = true }
        if mode == .speaking { sawSpeaking = true }
        waitingForConnection = mode == .connecting && !sawSpeaking
        guard try connection.ready(mode, focused: focus, now: .now) else {
            return .wait(mode == .speaking && focus == nil ? .focus : .stability)
        }
        if focus == false { return requestedFocus ? .wait(.focus) : .focus(editor) }
        return .send(editor)
    }
}
