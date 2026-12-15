import ApplicationServices
import CoreGraphics
import Foundation

/// Accessibility (AXUIElement) inspection and action helpers for Skydive and MockSkydive.
/// Editor objects remain local to the calling delivery task.
enum SkydiveAccessibilityHelper {
    static let minimumUsableTextAreaWidth: CGFloat = 20
    static let minimumUsableTextAreaHeight: CGFloat = 12

    private static let voiceActiveExactLabels: Set<String> = [
        "listening",
        "listening...",
        "listening…",
    ]
    private static let voiceActiveSubstrings: [String] = [
        "speak to skydive",
        "starting voice",
        "cancel voice connection",
        "stop and hide composer",
        "unmute microphone",
    ]

    // MARK: - Pure Testable Matchers

    static func isUsableTextAreaSize(_ size: CGSize) -> Bool {
        size.width >= minimumUsableTextAreaWidth && size.height >= minimumUsableTextAreaHeight
    }

    static func matchesExpandVoiceButtonLabel(_ text: String) -> Bool {
        let label = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return label == "expand voice input" || label == "展开语音输入"
    }

    static func matchesSendButtonLabel(_ text: String) -> Bool {
        let label = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return label == "send this request to skydive" || label == "将此请求发送给 skydive"
            || label == "向 skydive 发送此请求"
    }

    /// Use the same voice identities for the existing-session veto and for
    /// recognizing the newly opened composer. No identity alone grants an action.
    static func voiceControl(_ text: String) -> String? {
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "unmute microphone": "unmute microphone"
        case "mute microphone", "将麦克风静音", "麦克风静音", "静音麦克风": "mute microphone"
        case "speak to skydive", "与 skydive 对话", "与 skydive 交谈": "speak to skydive"
        case "cancel voice connection", "取消语音连接": "cancel voice connection"
        case "stop skydive", "停止 skydive", "停止skydive": "stop skydive"
        default: nil
        }
    }

    static func matchesVoiceActiveLabel(_ text: String) -> Bool {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        if voiceControl(normalized) != nil || voiceActiveExactLabels.contains(normalized) || indicatesConnection(normalized) {
            return true
        }
        return voiceActiveSubstrings.contains(where: { normalized.contains($0) })
    }

    /// Unknown cancellation labels also veto ordinary writing. Only the
    /// exact, separately verified connection pair may be observed until ready.
    static func indicatesConnection(_ text: String) -> Bool {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.hasPrefix("cancel voice ") || name.hasPrefix("取消语音")
    }

    // MARK: - Composer

    static func matchesLauncherFrame(_ frame: CGRect, candidates: [CGRect]) -> Bool {
        guard isUsableTextAreaSize(frame.size) else { return false }
        return candidates.contains { candidate in
            // CGWindow and AX both use global screen coordinates. Allow rounding
            // during display scaling, but never match by PID or focus alone.
            abs(candidate.minX - frame.minX) < 5 && abs(candidate.minY - frame.minY) < 5
                && abs(candidate.width - frame.width) < 5 && abs(candidate.height - frame.height) < 5
        }
    }

    static func hasUniqueLauncherWindows(cg: [CGRect], ax: [CGRect]) -> Bool {
        guard !cg.isEmpty, ax.count == cg.count else { return false }
        var matched = Set<Int>()
        for frame in cg {
            let indices = ax.indices.filter { matchesLauncherFrame(ax[$0], candidates: [frame]) }
            guard indices.count == 1, let index = indices.first, matched.insert(index).inserted else {
                return false
            }
        }
        return true
    }

    /// The caller has already verified the pinned primary window. The sole
    /// permitted gap is its original, noninteractive companion.
    static func voiceLayoutReady(
        original: Set<CGWindowID>, current: [CGWindowID], main: CGWindowID, matching: Int, paired: Bool
    ) throws -> Bool {
        let ids = Set(current)
        guard (1...2).contains(original.count), !original.contains(kCGNullWindowID),
              ids.count == current.count, ids.contains(main), ids.isSubset(of: original) else {
            throw SkydiveSubmissionBlock.targetChanged
        }
        if ids == original, paired, matching == original.count { return true }
        guard original.count == 2, matching == 1 else { throw SkydiveSubmissionBlock.ambiguousWindow }
        return false
    }

    struct ExpansionTarget {
        let window: AXUIElement
        let button: AXUIElement
        let frames: [CGRect]
        let windowID: CGWindowID?
        let backdropID: CGWindowID?
        let paired: Bool

        func matches(_ other: Self) -> Bool {
            guard CFEqual(window, other.window), windowID == other.windowID,
                  backdropID == other.backdropID, paired == other.paired else { return false }
            // SwiftUI can replace both buttons or resize the window as it
            // connects. Each fresh lookup must independently prove the whole
            // paired command bar. Never press an element from an older poll.
            if paired { return windowID != nil }
            return CFEqual(button, other.button) && frames == other.frames
        }

        func contains(_ editor: Editor) -> Bool {
            CFEqual(window, editor.window) && windowID == editor.windowID && backdropID == editor.backdropID
        }

        func requestExpansion(pid: pid_t) throws {
            try Task.checkCancellation()
            guard requestPress(button, pid: pid) else {
                throw SkydiveBridgeError.injectionFailed("无法展开 Skydive 输入框")
            }
        }
    }

    struct LauncherInspection {
        var report = SkydiveEditorDiagnostics()
        var overlay = SkydiveLauncherOverlay.clear
        var editor: Editor?
        var expansion: ExpansionTarget?
        var workingIDs: Set<CGWindowID> = []
        var connecting = false
        var hasVoicePair = false
        var composerMode: SkydiveFocusedReturn.Mode?
        var hasSessionIndicator = false
        var reusableText = false
        var plainText = false
        var idleClose: AXUIElement?
        var startVoice: AXUIElement?
        var pendingEditor: Editor?
        var unsafeVoiceControls = false
    }

    /// Use one AX snapshot for discovery and expansion. Seeing an Expand button
    /// does not prove that the editor is collapsed (voiceWithEditor has two).
    static func inspectLauncher(
        pid: pid_t, monitor: SkydiveStateMonitor, didWake: Bool, fromClosed: Bool = false,
        afterExpansion: Bool = false, includeMetadata: Bool = false, inspectSubmission: Bool = false,
        observer: RealSkydiveBridge.DeliveryObserver? = nil,
        visibleWindows: SkydiveStateMonitor.VisibleWindows? = nil, checkingIdleBar: Bool = false,
        joiningVoice: Bool = false
    ) -> LauncherInspection {
        var result = LauncherInspection()
        guard monitor.runningPID() == pid else { return result }
        let visible = visibleWindows ?? monitor.inspectWindows(for: pid)
        result.workingIDs = Set(visible.working.map(\.id))
        let windows = applicationWindows(pid: pid)
        result.overlay = inspectOverlay(
            pid: pid, monitor: monitor, visible: visible, windows: windows,
            didWake: didWake, fromClosed: fromClosed, checkingVisibleText: !didWake, report: &result.report
        )
        let roots = launcherWindows(
            windows, frames: visible.launcherFrames, hasLauncherLayer: visible.snapshot.hasOnscreenLauncherLayer
        )
        result.report.matchingWindowCount = roots.count
        if !didWake || includeMetadata || fromClosed || result.overlay.backdropID != nil {
            result.report.launcherWindowsVerified = roots.count == visible.launcherFrames.count
                && hasUniqueLauncherWindows(cg: visible.launcherFrames, ax: roots.compactMap(copyFrame))
        }
        var editors: [Editor] = []
        var buttons: [(window: AXUIElement, element: AXUIElement)] = []
        var hideButtons: [AXUIElement] = []
        var microphoneControls: Set<String> = []
        var incomplete = false
        var sawReadOnly = false
        var hasNonSendButton = false
        var hasActiveStatus = false
        for root in roots {
            var budget = 220
            _ = findElementDFS(root, depth: 0, maxDepth: 12, budget: &budget) { element in
                let role = copyStringAttribute(element, attribute: kAXRoleAttribute as CFString)
                if role == kAXTextAreaRole as String {
                    result.report.textAreaCount += 1
                    if isEditableTextRole(element), !editors.contains(where: { CFEqual($0.element, element) }) {
                        editors.append(Editor(
                            pid: pid, monitor: monitor, window: root, element: element, didWake: didWake, joiningVoice: joiningVoice,
                            backdropID: result.overlay.backdropID, afterExpansion: afterExpansion, observer: observer,
                            windowID: copyFrame(root).flatMap(visible.launcherID(matching:))
                        ))
                    } else if copyBoolAttribute(element, attribute: "AXEditable" as CFString) == false
                                || copyBoolAttribute(element, attribute: kAXEnabledAttribute as CFString) == false {
                        sawReadOnly = true
                    }
                } else if role == kAXButtonRole as String, isButton(element, includeDisabled: true) {
                    let labels = buttonLabels(element)
                    if joiningVoice, !labels.isEmpty, labels.contains(where: { label in
                        let value = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        return ["resume", "continue", "retry", "continue to resume", "批准", "继续", "继续任务", "重试"].contains(value)
                    }) { result.unsafeVoiceControls = true }
                    if !didWake {
                        if !hasOnlySendLabels(labels) { hasNonSendButton = true }
                        if labels.contains(where: matchesVoiceActiveLabel) { result.hasSessionIndicator = true }
                        if labels.contains(where: SkydiveIdleBar.isHideLabel) { hideButtons.append(element) }
                    }
                    if labels.contains(where: indicatesConnection) { result.connecting = true }
                    guard copyBoolAttribute(element, attribute: kAXEnabledAttribute as CFString) != false else { return false }
                    microphoneControls.formUnion(labels.compactMap(voiceControl))
                    if includeMetadata, labels.contains(where: matchesSendButtonLabel) {
                        result.report.sendButtonCount += 1
                    }
                    if labels.contains(where: matchesExpandVoiceButtonLabel),
                       !buttons.contains(where: { CFEqual($0.element, element) }) {
                        buttons.append((root, element))
                    }
                } else if (!didWake || (fromClosed && !afterExpansion)), role == kAXStaticTextRole as String,
                          buttonLabels(element).contains(where: matchesVoiceActiveLabel) {
                    hasActiveStatus = true
                    result.hasSessionIndicator = true
                }
                return false
            }
            if budget == 0 { incomplete = true }
        }
        result.report.usableTextAreaCount = editors.count
        if joiningVoice && editors.count == 1 { result.pendingEditor = editors.first }
        result.hasVoicePair = microphoneControls == ["mute microphone", "stop skydive"]
        result.report.expandButtonCount = buttons.count
        let mutedPair = monitor.allowIdleVoice && microphoneControls == ["unmute microphone", "stop skydive"]
        let typingPair = microphoneControls == ["speak to skydive", "stop skydive"] || mutedPair
        let freshTyping = didWake && fromClosed && !afterExpansion && typingPair
        let freshVoice = (didWake && fromClosed || joiningVoice) && (result.hasVoicePair || result.connecting)
        if (!didWake || freshTyping || freshVoice || includeMetadata || afterExpansion || result.overlay.backdropID != nil),
           editors.count == 1, let editor = editors.first {
            editor.fillMetadata(&result.report)
            if inspectSubmission { editor.inspectSubmission(&result.report) }
            if !incomplete, fromClosed || !didWake,
               !visible.snapshot.hasOnscreenAuxiliaryPanel, editor.windowID != nil,
               result.report.hasVerifiedTextEditor, result.overlay == .clear || result.report.hasSoleEmptyBackdrop {
                if typingPair || freshVoice {
                    let hide = !didWake && typingPair && hideButtons.count == 1 && visible.querySucceeded
                        && result.overlay == .clear && windows.count == 2 && roots.count == 2
                        ? hideButtons.first : nil
                    var voiceButton: AXUIElement?
                    let activating = typingPair && (checkingIdleBar || mutedPair)
                    let capture: ((AXUIElement) -> Void)? = activating ? { voiceButton = $0 } : nil
                    var mode: SkydiveFocusedReturn.Mode?
                    let issue = SkydiveFocusedReturn.controlBlock(
                        to: pid, window: editor.window, editor: editor.element, windows: windows,
                        checkingIdleBar: activating || hide != nil, idleClose: hide,
                        startVoice: capture, requireSpeaking: joiningVoice, capture: { mode = $0 }
                    )
                    if joiningVoice { result.report.submissionBlock = issue }
                    if issue == nil { result.composerMode = mode }
                    result.startVoice = voiceButton
                    if result.composerMode == .typing || result.composerMode == .muted { result.idleClose = hide }
                }
                result.reusableText = typingPair && (result.composerMode == .typing || result.composerMode == .muted)
                    && !hasActiveStatus && !result.connecting
                    && (!didWake || (freshTyping && result.report.focused == false))
                result.plainText = !didWake && !hasNonSendButton && !result.hasSessionIndicator && result.overlay == .clear
                    && result.report.focused == true && editor.returnFocusBlock == nil
            }
        }
        if result.overlay == .blocked || (!didWake && !joiningVoice && !result.reusableText
             && (result.hasSessionIndicator || result.overlay.backdropID != nil)) {
            result.report.status = .workingOverlay
        } else if case .mountingBackdrop = result.overlay {
            result.report.status = .mountingBackdrop
        } else if visible.launcherFrames.isEmpty {
            result.report.status = .noLauncher
        } else if roots.isEmpty {
            result.report.status = .noMatchingWindow
        } else if incomplete {
            result.report.status = .incompleteTree
        } else if editors.count > 1 {
            result.report.status = .ambiguousEditor
        } else if let editor = editors.first {
            let voiceEditor = freshVoice && result.composerMode != nil && result.report.focused != nil
            if editor.belongsToWindow, !freshTyping || result.report.focused == true || result.reusableText,
               result.overlay.backdropID == nil || result.report.hasVerifiedBackdropEditor || result.reusableText || voiceEditor,
               !afterExpansion || result.report.hasVerifiedVoiceEditor || voiceEditor {
                result.report.status = .ready
                result.editor = editor
            } else {
                result.report.status = .editorChanged
            }
        } else if sawReadOnly {
            result.report.status = .notWritable
        } else {
            result.report.status = .noEditor
            if (didWake && fromClosed || joiningVoice), !afterExpansion, result.report.hasLauncherLayer,
               result.report.launcherWindowsVerified, result.report.textAreaCount == 0,
               result.overlay != .hiddenVoice, windows.count == roots.count + visible.working.count,
               let target = buttons.first, buttons.allSatisfy({ CFEqual($0.window, target.window) }) {
                var verified: AXUIElement?
                if buttons.count == 1, hasOnlyExpandLabels(buttonLabels(target.element)),
                   SkydiveFocusedReturn.hasOnlyExpandControl(
                       target.element, pid: pid, window: target.window, windows: roots
                   ) {
                    verified = target.element
                } else if buttons.count == 2 {
                    verified = SkydiveFocusedReturn.pairedExpand(
                        buttons.map(\.element), pid: pid, window: target.window, windows: roots
                    )
                    result.report.pairedVoiceExpand = verified != nil
                }
                if let verified {
                    result.expansion = ExpansionTarget(
                        window: target.window, button: verified, frames: visible.launcherFrames,
                        windowID: copyFrame(target.window).flatMap(visible.launcherID(matching:)),
                        backdropID: result.overlay.backdropID, paired: buttons.count == 2
                    )
                }
            }
        }
        return result
    }

    /// Pin both references. If SwiftUI replaces the editor, do not continue in
    /// a different editor or send a draft from another window.
    final class Editor: SkydiveCommandEditor {
        let pid: pid_t
        let monitor: SkydiveStateMonitor
        let window: AXUIElement
        let element: AXUIElement

        private let didWake: Bool
        private let joiningVoice: Bool
        var claimsWriteAtSetter: Bool { joiningVoice }
        private let afterExpansion: Bool
        let backdropID: CGWindowID?
        let windowID: CGWindowID?
        private let observer: RealSkydiveBridge.DeliveryObserver?
        private var workingBeforePress: Set<CGWindowID>?
        private var verifiedLaunchers = Set<CGWindowID>()
        private var inspectedComposer = false
        private var initialMode: SkydiveFocusedReturn.Mode?
        private(set) var readRejection: SkydiveSubmissionBlock = .unreadableText

        init(
            pid: pid_t, monitor: SkydiveStateMonitor, window: AXUIElement, element: AXUIElement,
            didWake: Bool, joiningVoice: Bool, backdropID: CGWindowID?, afterExpansion: Bool,
            observer: RealSkydiveBridge.DeliveryObserver?, windowID: CGWindowID?
        ) {
            self.pid = pid
            self.monitor = monitor
            self.window = window
            self.element = element
            self.didWake = didWake
            self.joiningVoice = joiningVoice
            self.backdropID = backdropID
            self.windowID = windowID
            self.afterExpansion = afterExpansion
            self.observer = observer
        }

        fileprivate var belongsToWindow: Bool {
            var ownerPID: pid_t = 0
            guard AXUIElementGetPid(element, &ownerPID) == .success, ownerPID == pid else { return false }
            if let owner = copyElementAttribute(element, kAXWindowAttribute as CFString) {
                return CFEqual(owner, window)
            }
            return ancestorMatches
        }

        /// After AppKit orders the same panel out and back, the editor can
        /// survive while its old window is permanently invalidated.
        func replacesInvalidWindow(of previous: Editor) -> Bool {
            guard previous.pid == pid, let windows = copyAXWindows(appElement: AXUIElementCreateApplication(pid)),
                  windows.filter({ CFEqual($0, window) }).count == 1,
                  !windows.contains(where: { CFEqual($0, previous.window) }) else { return false }
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(
                previous.window, kAXRoleAttribute as CFString, &value
            ) == .invalidUIElement
        }

        private var ancestorMatches: Bool {
            var node = element
            for _ in 0..<12 {
                guard let parent = copyElementAttribute(node, kAXParentAttribute as CFString) else { return false }
                if CFEqual(parent, window) { return true }
                if CFEqual(parent, node) { return false }
                node = parent
            }
            return false
        }

        fileprivate func fillMetadata(_ report: inout SkydiveEditorDiagnostics) {
            var owner: AnyObject?
            report.ownerStatus = AXUIElementCopyAttributeValue(
                element, kAXWindowAttribute as CFString, &owner
            ).rawValue
            report.ownerMatches = asAXElement(owner).map { CFEqual($0, window) }
            report.ancestorMatches = ancestorMatches
            report.focused = copyBoolAttribute(element, attribute: kAXFocusedAttribute as CFString)
            var names: CFArray?
            if AXUIElementCopyAttributeNames(element, &names) == .success {
                report.supportsCharacterCount = (names as? [String])?.contains(kAXNumberOfCharactersAttribute as String)
            }
            var writable = DarwinBoolean(false)
            let selected = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &writable)
            report.selectedTextStatus = selected.rawValue
            if selected == .success { report.selectedTextWritable = writable.boolValue }
            let value = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable)
            report.valueStatus = value.rawValue
            if value == .success { report.valueWritable = writable.boolValue }
        }

        private func currentWorkingIDs(observing: Bool = false) -> Set<CGWindowID>? {
            readRejection = .targetChanged
            guard monitor.runningPID() == pid else { return nil }
            if !didWake, initialMode == nil, !joiningVoice, let focus = returnFocusBlock {
                readRejection = focus
                return nil
            }
            if !observing && (backdropID != nil || afterExpansion || !didWake || initialMode != nil) {
                // Never inherit an exception from an earlier snapshot. The
                // same dialog, window and sole focused editor must still exist.
                let visible = monitor.inspectWindows(for: pid)
                let current = inspectLauncher(
                    pid: pid, monitor: monitor, didWake: didWake, fromClosed: didWake, afterExpansion: afterExpansion,
                    visibleWindows: visible, joiningVoice: joiningVoice
                )
                if joiningVoice {
                    do {
                        try SkydiveVoiceTransition.checkActivity(
                            visible: visible, report: current.report, unsafeVoiceControls: current.unsafeVoiceControls
                        )
                    } catch {
                        readRejection = current.report.targetHasOutput == true ? .targetOutput : .activeSession
                        return nil
                    }
                    guard visible.querySucceeded, !visible.snapshot.hasOnscreenAuxiliaryPanel,
                          visible.launcherFrames.count <= 2, current.report.launcherWindowsVerified else {
                        readRejection = .incompleteTree
                        return nil
                    }
                }
                if let initialMode, !initialMode.accepts(current.composerMode, requireSpeaking: joiningVoice) {
                    readRejection = current.report.submissionBlock ?? (current.composerMode == nil ? .incompleteTree : .activeSession)
                    return nil
                }
                if !didWake, !joiningVoice, !(initialMode == .typing ? current.reusableText : current.plainText) {
                    readRejection = .activeSession
                    return nil
                }
                if current.report.targetHasOutput == true {
                    readRejection = .targetOutput
                    return nil
                }
                if current.overlay == .blocked {
                    readRejection = .activeSession
                    return nil
                }
                if current.report.textAreaCount > 1 {
                    readRejection = .multipleEditors
                    return nil
                }
                guard current.overlay.backdropID == backdropID else { return nil }
                guard let editor = current.editor else {
                    readRejection = .incompleteTree
                    return nil
                }
                guard CFEqual(window, editor.window), CFEqual(element, editor.element),
                      windowID == nil || windowID == editor.windowID else { return nil }
                if joiningVoice { verifiedLaunchers = Set(visible.launcherIDs) }
                return current.workingIDs
            }
            let visible = monitor.inspectWindows(for: pid)
            if copyBoolAttribute(window, attribute: "AXHidden" as CFString) == true {
                readRejection = .windowHidden
                return nil
            }
            readRejection = .incompleteTree
            if let windowID, visible.snapshot.hasOnscreenLauncherLayer, !visible.launcherIDs.contains(windowID) {
                readRejection = .targetChanged
                return nil
            }
            guard belongsToWindow, isEditableTextRole(element) else { return nil }
            if joiningVoice, visible.working.contains(where: { $0.layer != 102 }) {
                readRejection = .activeSession
                return nil
            }
            if !observing || windowID == nil {
                guard let frame = copyFrame(window), matchesLauncherFrame(frame, candidates: visible.launcherFrames),
                      windowID == nil || visible.launcherID(matching: frame) == windowID else { return nil }
            } else if !visible.snapshot.hasOnscreenLauncherLayer {
                return nil
            }
            // A new hint can appear alongside the editor. Only probe the
            // original window, field and work layers here. Submission always
            // rescans the full composer and rechecks the exact string.
            if visible.working.isEmpty && backdropID == nil { return [] }
            var report = SkydiveEditorDiagnostics()
            let overlay = inspectOverlay(
                pid: pid, monitor: monitor, visible: visible, didWake: didWake,
                fromClosed: didWake && backdropID != nil, checkingVisibleText: !didWake && (initialMode == .typing || joiningVoice),
                report: &report
            )
            if overlay == .blocked || overlay.backdropID != backdropID {
                readRejection = report.targetHasOutput == true ? .targetOutput : .activeSession
                return nil
            }
            if case .mountingBackdrop = overlay { return nil }
            return Set(visible.working.map(\.id))
        }

        var value: String? { readValue(observing: false) }
        var observedValue: String? { readValue(observing: true) }

        private func readValue(observing: Bool) -> String? {
            guard currentWorkingIDs(observing: observing) != nil else { return nil }
            readRejection = .unreadableText
            return copyStringAttribute(element, attribute: kAXValueAttribute as CFString)
        }

        func write(
            _ text: String, via method: SkydiveDeliveryMethod, beforeSetting: () throws -> Void
        ) async throws -> Bool {
            let attribute: CFString
            switch method {
            case .axSelectedText: attribute = kAXSelectedTextAttribute as CFString
            case .axValue: attribute = kAXValueAttribute as CFString
            case .targetedUnicode:
                guard backdropID == nil, initialMode == nil else { throw SkydiveBridgeError.editorNotWritable }
                try await typeInFocusedEditor(text, beforeSetting: beforeSetting)
                return true
            }

            var settable = DarwinBoolean(false)
            let status = AXUIElementIsAttributeSettable(element, attribute, &settable)
            if status == .attributeUnsupported || status == .notImplemented { return false }
            guard status == .success else { throw SkydiveBridgeError.editorChanged }
            guard settable.boolValue else { return false }
            try Task.checkCancellation()
            guard value == "", initialMode == nil || returnFocusBlock == nil else { throw SkydiveBridgeError.editorChanged }
            if joiningVoice { try checkVoiceEmpty() } else { try beforeSetting() }
            guard belongsToWindow, (didWake && initialMode == nil) || returnFocusBlock == nil,
                  copyStringAttribute(element, attribute: kAXValueAttribute as CFString) == ""
            else { throw SkydiveBridgeError.editorChanged }
            try Task.checkCancellation()
            if joiningVoice {
                // The preceding focus and AX reads can cross the deadline.
                // Recheck HAL and claim the write just before the only setter.
                try beforeSetting()
                guard let scope = SkydiveReceiptObservation.current else { throw CancellationError() }
                try scope.authorizeVoiceDelivery()
                guard scope.beginWriteAttempt() else { throw CancellationError() }
            }
            switch AXUIElementSetAttributeValue(element, attribute, text as CFString) {
            case .success: return true
            case .attributeUnsupported, .notImplemented:
                if joiningVoice { throw SkydiveBridgeError.editorNotWritable }
                return false
            default: throw SkydiveBridgeError.injectionFailed("无法核实写入结果，未发送")
            }
        }

        /// Compatibility path for editors which expose no writable AX text
        /// attribute. No activation, global keystrokes or synthetic Return.
        private func typeInFocusedEditor(_ text: String, beforeSetting: () throws -> Void) async throws {
            guard !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
                throw SkydiveBridgeError.injectionFailed("定向按键无法安全输入控制字符，未发送")
            }
            let app = AXUIElementCreateApplication(pid)
            var prefix = ""
            for chunk in SkydiveInputSynthesizer.utf16Chunks(for: text) {
                try Task.checkCancellation()
                guard value?.utf8.elementsEqual(prefix.utf8) == true,
                      let focused = copyElementAttribute(app, kAXFocusedUIElementAttribute as CFString),
                      CFEqual(focused, element),
                      let keyWindow = copyElementAttribute(app, kAXFocusedWindowAttribute as CFString),
                      CFEqual(keyWindow, window)
                else {
                    if prefix.isEmpty { throw SkydiveBridgeError.editorNotWritable }
                    throw SkydiveBridgeError.injectionFailed("输入框或焦点已变化，未发送")
                }
                try beforeSetting()
                try Task.checkCancellation()
                try SkydiveInputSynthesizer.postUnicodeChunk(chunk, to: pid)
                prefix.append(String(decoding: chunk, as: UTF16.self))
                try await Task.sleep(for: .milliseconds(12))
            }
        }

        var returnFocusBlock: SkydiveSubmissionBlock? {
            SkydiveFocusedReturn.focusBlock(to: pid, window: window, editor: element)
        }

        func matches(_ other: Editor) -> Bool {
            pid == other.pid && windowID == other.windowID && backdropID == other.backdropID
                && CFEqual(window, other.window) && CFEqual(element, other.element)
        }

        func checkIdleBarEmpty() throws {
            let fields = attributes(element, [
                kAXValueAttribute, kAXNumberOfCharactersAttribute, kAXPlaceholderValueAttribute
            ])
            try SkydiveIdleBar.requireEmpty(
                value: fields[kAXValueAttribute] as? String,
                count: (fields[kAXNumberOfCharactersAttribute] as? NSNumber)?.intValue,
                placeholder: fields[kAXPlaceholderValueAttribute] as? String
            )
        }

        /// Missing AX attributes are a transient failure. Positive evidence
        /// of a draft is final, even if the other attribute is unavailable.
        func checkVoiceEmpty(requireReadable: Bool = true) throws {
            let fields = attributes(element, [kAXValueAttribute, kAXNumberOfCharactersAttribute])
            let empty = (fields[kAXValueAttribute] as? String)?.isEmpty
            let count = (fields[kAXNumberOfCharactersAttribute] as? NSNumber)?.intValue
            if empty == false || (count ?? 0) > 0 { throw SkydiveIdleBar.draft }
            if requireReadable && (empty != true || count != 0) { throw SkydiveIdleBar.Wait.reading }
        }

        enum ActivationFocus: Equatable {
            case noneSelected(frontmost: Bool), window, editor

            /// AXFocusedWindow identifies the window. AXFocused identifies
            /// which element owns focus inside it, often just the editor.
            static func confirmed(
                windowMatches: Bool, fieldFocused: Bool, windowFocused: Bool?,
                focusedIsField: Bool, focusedIsWindow: Bool
            ) -> Self? {
                guard windowMatches, focusedIsField != focusedIsWindow else { return nil }
                if fieldFocused && focusedIsField { return .editor }
                if !fieldFocused && focusedIsWindow && windowFocused == true { return .window }
                return nil
            }
        }

        var activationFocus: ActivationFocus? {
            let app = AXUIElementCreateApplication(pid)
            var key: AnyObject?
            var focus: AnyObject?
            let windowStatus = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &key)
            let focusStatus = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focus)
            guard let fieldFocused = copyBoolAttribute(element, attribute: kAXFocusedAttribute as CFString) else {
                return nil
            }
            let windowFocused = copyBoolAttribute(window, attribute: kAXFocusedAttribute as CFString)
            if windowStatus == .noValue, focusStatus == .noValue, !fieldFocused, windowFocused == false,
               let frontmost = copyBoolAttribute(app, attribute: kAXFrontmostAttribute as CFString) {
                return .noneSelected(frontmost: frontmost)
            }
            guard windowStatus == .success, focusStatus == .success,
                  let key = asAXElement(key), let focus = asAXElement(focus) else { return nil }
            return ActivationFocus.confirmed(
                windowMatches: CFEqual(key, window), fieldFocused: fieldFocused, windowFocused: windowFocused,
                focusedIsField: CFEqual(focus, element), focusedIsWindow: CFEqual(focus, window)
            )
        }

        /// A temporarily missing key window or first responder is not proof
        /// that someone else took over. A different, known responder is.
        func voiceFocus() throws -> Bool? {
            switch activationFocus {
            case .editor: return true
            case .window: return false
            case .noneSelected: return nil
            case nil:
                let app = AXUIElementCreateApplication(pid)
                if let key = copyElementAttribute(app, kAXFocusedWindowAttribute as CFString),
                   !CFEqual(key, window) { throw SkydiveIdleBar.otherWindow }
                if let selected = copyElementAttribute(app, kAXFocusedUIElementAttribute as CFString),
                   !CFEqual(selected, window), !CFEqual(selected, element) { throw SkydiveIdleBar.userControl }
                return nil
            }
        }

        /// Called only after two stable, empty, speaking observations. Leave
        /// asynchronous focus confirmation to the same bounded polling loop.
        func requestVoiceFocus(beforeAction: () throws -> Void) throws {
            initialMode = .speaking
            guard currentWorkingIDs() != nil else {
                try SkydiveVoiceTransition.reject(readRejection, observer: observer)
                throw SkydiveIdleBar.Wait.preflight
            }
            try checkVoiceEmpty()
            guard SkydiveFocusedReturn.textFocus(pid: pid, window: window, editor: element) == .restingWindow else {
                throw SkydiveIdleBar.Wait.focus
            }
            try beforeAction()
            _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            observer?(.focusingEditor, nil)
        }

        func requestVoice(
            _ button: AXUIElement, focus: ActivationFocus, scope: SkydiveReceiptObservation,
            checkInput: () throws -> Void
        ) throws {
            let latest = inspectLauncher(pid: pid, monitor: monitor, didWake: false, checkingIdleBar: true)
            guard latest.reusableText, let current = latest.editor, matches(current),
                  let action = latest.startVoice, CFEqual(action, button), activationFocus == focus
            else { throw SkydiveIdleBar.unavailable }
            try checkIdleBarEmpty()
            try checkInput()
            try Task.checkCancellation()
            guard scope.beginIdleVoicePreparation() else { throw SkydiveIdleBar.unavailable }
            guard requestPress(action, pid: pid) else { throw SkydiveIdleBar.voicePending }
            observer?(.speakRequested, latest.report)
        }

        /// The window itself may be first responder. Never take focus from a
        /// different control, reclaim lost focus or interact with voice buttons.
        func prepareComposer(
            mode: SkydiveFocusedReturn.Mode, initialFocus: Bool?,
            checkInput: () throws -> Void
        ) async throws {
            guard let initialFocus, windowID != nil,
                  joiningVoice ? mode == .speaking : (didWake ? mode != .typing : (!afterExpansion && mode == .typing)) else {
                throw SkydiveBridgeError.editorChanged
            }
            initialMode = mode
            let blocked = joiningVoice ? SkydiveIdleBar.focusUnavailable
                : SkydiveBridgeError.injectionFailed("当前文字输入框没有稳定焦点，未发送")
            let draft = SkydiveBridgeError.injectionFailed("已保留 Skydive 草稿，未发送")
            func checkEmpty() throws {
                if joiningVoice { return try checkVoiceEmpty() }
                guard let text = copyStringAttribute(element, attribute: kAXValueAttribute as CFString) else {
                    throw SkydiveBridgeError.editorUnreadable
                }
                guard text.isEmpty else { throw draft }
            }
            func focus() -> SkydiveFocusedReturn.TextFocus {
                SkydiveFocusedReturn.textFocus(pid: pid, window: window, editor: element)
            }
            try checkEmpty()
            let expected: SkydiveFocusedReturn.TextFocus = initialFocus ? .editor : .restingWindow
            guard focus() == expected, currentWorkingIDs() != nil else { throw blocked }
            try checkInput()
            guard focus() == expected else { throw blocked }
            try checkEmpty()
            if !initialFocus {
                try Task.checkCancellation()
                let result = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                observer?(.focusingEditor, nil)
                guard result == .success else { throw blocked }
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(350))
                var current = focus()
                while current == .restingWindow && ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(15))
                    current = focus()
                }
                guard current == .editor else { throw blocked }
            }
            try checkInput()
            guard returnFocusBlock == nil else { throw blocked }
            try checkEmpty()
        }

        /// Structural eligibility only. This probe neither reads the draft
        /// nor grants permission to send an existing editor's contents.
        fileprivate func inspectSubmission(_ report: inout SkydiveEditorDiagnostics) {
            switch sendButton(in: window) {
            case .success: report.submissionMethod = .axPress
            case .failure(.sendMissing):
                report.submissionBlock = returnFocusBlock
                    ?? SkydiveFocusedReturn.controlBlock(to: pid, window: window, editor: element)
                if report.submissionBlock == nil { report.submissionMethod = .targetedReturn }
            case .failure(let reason): report.submissionBlock = reason
            }
        }

        func sendAction(returnState: SkydiveReturnState) throws -> Result<SkydiveSubmitAction, SkydiveSubmissionBlock> {
            if joiningVoice {
                guard returnState != .disabled else { return .failure(.sendMissing) }
                guard let windows = try submissionWindows() else { return .failure(.ambiguousWindow) }
                guard returnState == .ready else { return .failure(.sendMissing) }
                return .success { [self] expected, recheck in
                    try postReturn(expected, windows: windows, recheck: recheck)
                }
            }
            if initialMode != nil {
                // Verified composers get one addressed Return after a stable
                // exact readback. No microphone or stop action is eligible.
                return returnState == .ready ? .success(submitFocusedReturn) : .failure(.sendMissing)
            }
            // Use the stability interval to inspect the controls. Only the
            // final fresh scan can authorize a key, never this preliminary one.
            if returnState == .stabilizing && inspectedComposer { return .failure(.sendMissing) }
            var controlIssue: SkydiveSubmissionBlock?
            if didWake, returnState != .disabled, !inspectedComposer {
                controlIssue = SkydiveFocusedReturn.controlBlock(to: pid, window: window, editor: element)
                if controlIssue == nil {
                    inspectedComposer = true
                    return returnState == .ready ? .success(submitFocusedReturn) : .failure(.sendMissing)
                }
            }
            switch sendButton(in: window) {
            case .failure(.sendMissing) where didWake && returnState == .ready:
                if let controlIssue { return .failure(controlIssue) }
                return inspectedComposer ? .success(submitFocusedReturn) : .failure(.incompleteTree)
            case .failure(let reason):
                return .failure(reason)
            case .success(let button):
                return .success { [self] expected, recheck in
                    guard case .success(let current) = sendButton(in: window), CFEqual(current, button) else {
                        throw SkydiveSubmissionBlock.sendChanged
                    }
                    guard let overlays = currentWorkingIDs() else { throw readRejection }
                    guard !monitor.hasActiveOutput(pid: pid) else { throw SkydiveSubmissionBlock.targetOutput }
                    workingBeforePress = overlays
                    try recheck()
                    if !didWake, let focus = returnFocusBlock { throw focus }
                    let value = copyStringAttribute(element, attribute: kAXValueAttribute as CFString)
                    guard value?.utf8.elementsEqual(expected.utf8) == true else {
                        throw SkydiveSubmissionBlock.changedText
                    }
                    try Task.checkCancellation()
                    try SkydiveReceiptObservation.current?.beginSubmission()
                    guard requestPress(button, pid: pid, observer: observer) else {
                        throw SkydiveSubmissionBlock.sendChanged
                    }
                    return .axPress
                }
            }
        }

        private func submitFocusedReturn(
            _ expected: String, recheck: () throws -> Void
        ) throws -> SkydiveSubmissionMethod? {
            guard let windows = try submissionWindows() else { throw SkydiveSubmissionBlock.ambiguousWindow }
            return try postReturn(expected, windows: windows, recheck: recheck)
        }

        /// A companion panel may lag its CG frame while the editor grows.
        /// Only this read-only result can go back to the stability loop.
        /// Any primary or control mismatch is terminal, never a new target.
        private func submissionWindows() throws -> [AXUIElement]? {
            guard monitor.runningPID() == pid, let windows = copyAXWindows(appElement: AXUIElementCreateApplication(pid)),
                  belongsToWindow, isEditableTextRole(element) else {
                throw SkydiveSubmissionBlock.targetChanged
            }
            let visible = monitor.inspectWindows(for: pid)
            var report = SkydiveEditorDiagnostics()
            let overlay = inspectOverlay(
                pid: pid, monitor: monitor, visible: visible, windows: windows,
                didWake: didWake, fromClosed: didWake, checkingVisibleText: !didWake && (initialMode == .typing || joiningVoice),
                report: &report
            )
            if joiningVoice {
                guard visible.querySucceeded, !visible.snapshot.hasOnscreenAuxiliaryPanel,
                      visible.launcherFrames.count <= 2, !visible.working.contains(where: { $0.layer != 102 }) else {
                    throw SkydiveSubmissionBlock.activeSession
                }
            }
            guard overlay != .blocked, overlay.backdropID == backdropID else { throw SkydiveSubmissionBlock.activeSession }
            if case .mountingBackdrop = overlay { throw SkydiveSubmissionBlock.activeSession }
            let roots = launcherWindows(windows, frames: visible.launcherFrames, hasLauncherLayer: true)
            guard report.hasLauncherLayer, roots.filter({ CFEqual($0, window) }).count == 1,
                  let frame = copyFrame(window), let currentID = visible.launcherID(matching: frame),
                  windowID == currentID else { throw SkydiveSubmissionBlock.targetChanged }
            guard !monitor.hasActiveOutput(pid: pid) else { throw SkydiveSubmissionBlock.targetOutput }
            let matched = hasUniqueLauncherWindows(cg: visible.launcherFrames, ax: roots.compactMap(copyFrame))
            if joiningVoice {
                let ready = try SkydiveAccessibilityHelper.voiceLayoutReady(
                    original: verifiedLaunchers, current: visible.launcherIDs, main: currentID,
                    matching: roots.count, paired: matched
                )
                if !ready {
                    var mode: SkydiveFocusedReturn.Mode?
                    if let block = SkydiveFocusedReturn.controlBlock(
                        to: pid, window: window, editor: element, windows: windows, requireSpeaking: true,
                        capture: { mode = $0 }
                    ) { throw block }
                    guard mode == .speaking else { throw SkydiveSubmissionBlock.activeSession }
                    return nil
                }
            } else if !matched { throw SkydiveSubmissionBlock.ambiguousWindow }
            workingBeforePress = Set(visible.working.map(\.id))
            return windows
        }

        private func postReturn(
            _ expected: String, windows: [AXUIElement], recheck: () throws -> Void
        ) throws -> SkydiveSubmissionMethod? {
            try SkydiveFocusedReturn.post(
                to: pid, window: window, editor: element, expected: expected, windows: windows,
                initialMode: initialMode, requireSpeaking: joiningVoice, beforePosting: recheck
            )
            observer?(.returnRequested, nil)
            return .targetedReturn
        }

        var didConsumeText: Bool {
            guard monitor.runningPID() == pid else { return false }
            if copyStringAttribute(element, attribute: kAXValueAttribute as CFString) == "" {
                return true
            }
            guard let workingBeforePress else { return false }
            let visible = monitor.inspectWindows(for: pid)
            guard !visible.snapshot.hasOnscreenLauncherLayer, !visible.working.isEmpty else { return false }
            return hasNewWorkingOverlay(
                visible.working, previous: workingBeforePress, axWindows: windowVisibility(applicationWindows(pid: pid))
            )
        }
    }

    /// Read-only Accessibility scan detecting Skydive voice-session UI labels during WebRTC ramp-up.
    /// Skips editable text fields so user-typed content never causes a false positive.
    static func hasVoiceActiveIndicator(pid: Int32) -> Bool {
        let appElement = AXUIElementCreateApplication(pid)
        guard let windows = copyAXWindows(appElement: appElement), !windows.isEmpty else {
            return false
        }
        var remainingBudget = 160
        for window in windows {
            if findElementDFS(
                window,
                depth: 0,
                maxDepth: 10,
                budget: &remainingBudget,
                predicate: isVoiceActiveElement
            ) != nil {
                return true
            }
            if remainingBudget <= 0 { break }
        }
        return false
    }

    // MARK: - Private AX Traversal

    /// The action can remove its own button before AX replies. In particular
    /// expanding the voice panel replaces its entire view. Wait for the editor
    /// or the submission acknowledgement and never issue a second press.
    private static func requestPress(
        _ button: AXUIElement, pid: pid_t, observer: RealSkydiveBridge.DeliveryObserver? = nil
    ) -> Bool {
        var owner: pid_t = 0
        guard AXUIElementGetPid(button, &owner) == .success, owner == pid, !Task.isCancelled else { return false }
        let status = AXUIElementPerformAction(button, kAXPressAction as CFString)
        // Emit this only after calling AX. A stale button or denied preflight
        // must never appear in the diagnostics as a submission attempt.
        observer?(.pressRequested, nil)
        return mayHavePerformedPress(status)
    }

    static func mayHavePerformedPress(_ status: AXError) -> Bool {
        switch status {
        case .success, .invalidUIElement, .cannotComplete, .failure:
            return true
        default:
            return false
        }
    }

    /// Disabled or duplicated submission controls never permit Return.
    private static func sendButton(in window: AXUIElement) -> Result<AXUIElement, SkydiveSubmissionBlock> {
        var match: AXUIElement?
        var conflicting = false
        var budget = 220
        let ambiguous = findElementDFS(window, depth: 0, maxDepth: 12, budget: &budget) { element in
            guard isButton(element, includeDisabled: true) else { return false }
            let labels = buttonLabels(element)
            guard labels.contains(where: matchesSendButtonLabel) else { return false }
            guard hasOnlySendLabels(labels) else {
                conflicting = true
                return true
            }
            if let match { return !CFEqual(match, element) }
            match = element
            return false
        } != nil
        if conflicting { return .failure(.conflictingLabels) }
        if ambiguous { return .failure(.sendAmbiguous) }
        guard budget > 0 else { return .failure(.incompleteTree) }
        guard let match else { return .failure(.sendMissing) }
        guard copyBoolAttribute(match, attribute: kAXEnabledAttribute as CFString) == true else {
            return .failure(.sendDisabled)
        }
        guard let owner = copyElementAttribute(match, kAXWindowAttribute as CFString),
              CFEqual(owner, window) else { return .failure(.wrongOwner) }
        return .success(match)
    }

    private static func matchingButton(
        window: AXUIElement, includeDisabled: Bool = false, matcher: (String) -> Bool
    ) -> AXUIElement? {
        var budget = 220
        return findElementDFS(
            window, depth: 0, maxDepth: 12, budget: &budget,
            predicate: { element in
                isButton(element, includeDisabled: includeDisabled) && buttonLabels(element).contains(where: matcher)
            }
        )
    }

    static func hitIdleBar(_ surface: SkydiveIdleBar.Surface) -> Bool {
        var hit: AXUIElement?
        let point = surface.center
        var owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(
            AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit
        ) == .success, let hit, AXUIElementGetPid(hit, &owner) == .success, owner == surface.pid,
           let role = copyStringAttribute(hit, attribute: kAXRoleAttribute as CFString),
           role == "AXGroup",
           let window = copyElementAttribute(hit, kAXWindowAttribute as CFString),
           let frame = copyFrame(window), matchesLauncherFrame(frame, candidates: [surface.frame]) else { return false }
        return true
    }

    /// When the field isn't mounted there is no AXPlaceholderValue to query.
    /// Accept only the measured passive two-window hierarchy. A frame alone
    /// is never enough, and no labels or draft contents need to be read.
    static func dormantSurface(
        pid: pid_t, visible: SkydiveStateMonitor.VisibleWindows
    ) -> SkydiveIdleBar.Surface? {
        guard visible.querySucceeded, visible.snapshot == .init(hasOnscreenLauncherLayer: true),
              visible.launcherFrames.count == 2 else { return nil }
        let app = AXUIElementCreateApplication(pid)
        guard let windows = copyAXWindows(appElement: app), windows.count == 2,
              let main = copyElementAttribute(app, kAXFocusedWindowAttribute as CFString),
              windows.contains(where: { CFEqual($0, main) }),
              let other = windows.first(where: { !CFEqual($0, main) }),
              let frame = copyFrame(main), let auxiliary = copyFrame(other) else { return nil }

        func children(_ element: AXUIElement, role: String) -> [AXUIElement]? {
            var owner: pid_t = 0
            var actions: CFArray?
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
                  AXUIElementCopyActionNames(element, &actions) == .success,
                  actions as? [String] == (role == "AXWindow" ? ["AXRaise"] : []) else { return nil }
            let navigation = "AXChildrenInNavigationOrder"
            let values = attributes(element, [kAXRoleAttribute, kAXChildrenAttribute, navigation, "AXHidden"])
            guard values[kAXRoleAttribute] as? String == role, values["AXHidden"] as? Bool != true,
                  let nodes = values[kAXChildrenAttribute] as? [AXUIElement],
                  let ordered = values[navigation] as? [AXUIElement], nodes.count == ordered.count,
                  nodes.count <= 5,
                  nodes.allSatisfy({ node in
                      nodes.filter { CFEqual(node, $0) }.count == 1 && ordered.contains { CFEqual(node, $0) }
                  })
            else { return nil }
            return nodes
        }

        func groups(_ window: AXUIElement, focused: Bool) -> [AXUIElement]? {
            let flags = attributes(window, [kAXFocusedAttribute, kAXModalAttribute, kAXMinimizedAttribute, "AXFullScreen"])
            guard flags[kAXFocusedAttribute] as? Bool == focused, flags[kAXModalAttribute] as? Bool == false,
                  flags[kAXMinimizedAttribute] as? Bool == false, flags["AXFullScreen"] as? Bool == false
            else { return nil }
            for key in [kAXDefaultButtonAttribute, kAXCancelButtonAttribute, kAXCloseButtonAttribute] {
                var button: AnyObject?
                let status = AXUIElementCopyAttributeValue(window, key as CFString, &button)
                guard status == .noValue || status == .attributeUnsupported else { return nil }
            }
            return children(window, role: kAXWindowRole as String)
        }

        guard let second = groups(other, focused: false), second.count == 1,
              children(second[0], role: kAXGroupRole as String)?.isEmpty == true,
              let first = groups(main, focused: true), first.count == 2 else { return nil }
        let branches = first.compactMap { children($0, role: kAXGroupRole as String) }
        guard branches.count == 2, branches.contains(where: { $0.isEmpty }),
              let leaves = branches.first(where: { $0.count == 5 }) else { return nil }
        var bars: [CGRect] = []
        var placeholders = 0
        for leaf in leaves {
            let values = attributes(leaf, [kAXRoleAttribute, kAXSizeAttribute])
            guard let role = values[kAXRoleAttribute] as? String, let size = asSize(values[kAXSizeAttribute]),
                  children(leaf, role: role)?.isEmpty == true else { return nil }
            if role == "AXUnknown", size == .zero {
                placeholders += 1
            } else {
                guard role == kAXGroupRole as String, let rect = copyFrame(leaf) else { return nil }
                if SkydiveIdleBar.Surface.matchesSize(rect.size, width: 240, height: 36) { bars.append(rect) }
            }
        }
        guard placeholders == 3, bars.count == 1,
              let focus = copyElementAttribute(app, kAXFocusedUIElementAttribute as CFString), CFEqual(focus, main),
              let key = copyElementAttribute(app, kAXFocusedWindowAttribute as CFString), CFEqual(key, main)
        else { return nil }
        return .init(pid: pid, visible: visible, frame: frame, auxiliary: auxiliary, bar: bars[0])
    }

    static func hasNoVisibleWindows(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        guard let windows = copyAXWindows(appElement: app) else { return false }
        var focus: AnyObject?
        let status = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focus)
        guard status == .noValue || status == .attributeUnsupported else { return false }
        return windows.allSatisfy { copyBoolAttribute($0, attribute: "AXHidden" as CFString) == true }
    }

    private static func applicationWindows(pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        let values = attributes(app, [kAXWindowsAttribute, kAXFocusedWindowAttribute])
        var windows = values[kAXWindowsAttribute] as? [AXUIElement] ?? []
        if let focused = asAXElement(values[kAXFocusedWindowAttribute]),
           !windows.contains(where: { CFEqual($0, focused) }) {
            windows.append(focused)
        }
        return windows
    }

    private static func launcherWindows(
        _ windows: [AXUIElement], frames: [CGRect], hasLauncherLayer: Bool
    ) -> [AXUIElement] {
        windows.filter { window in
            guard let frame = copyFrame(window), matchesLauncherFrame(frame, candidates: frames),
                  copyBoolAttribute(window, attribute: "AXHidden" as CFString) != true
            else { return false }
            if hasLauncherLayer { return true }
            return matchingButton(window: window, includeDisabled: true) {
                matchesExpandVoiceButtonLabel($0) || matchesSendButtonLabel($0)
            } != nil
        }
    }

    /// CG can report the cursor and drawing overlays onscreen before a voice
    /// launcher has a task. Require a unique AXHidden=true counterpart per
    /// overlay. Unmatched, ambiguous and other overlay types stay blocking.
    static func verifiedHiddenCount(
        _ overlays: [SkydiveStateMonitor.WorkingWindow], axWindows: [(frame: CGRect, hidden: Bool?)]
    ) -> Int {
        var consumed = Set<Int>()
        for overlay in overlays where overlay.layer == 105 || overlay.layer == 106 {
            let indices = axWindows.indices.filter {
                matchesLauncherFrame(axWindows[$0].frame, candidates: [overlay.frame])
            }
            if indices.count == 1, let index = indices.first, axWindows[index].hidden == true {
                consumed.insert(index)
            }
        }
        return consumed.count
    }

    private static func hiddenWorkingCount(
        _ overlays: [SkydiveStateMonitor.WorkingWindow], windows: [AXUIElement]
    ) -> Int {
        guard !overlays.isEmpty else { return 0 }
        return verifiedHiddenCount(overlays, axWindows: windowVisibility(windows))
    }

    private static func windowVisibility(_ windows: [AXUIElement]) -> [(frame: CGRect, hidden: Bool?)] {
        windows.compactMap { window in
            guard let frame = copyFrame(window) else { return nil }
            return (frame, copyBoolAttribute(window, attribute: "AXHidden" as CFString))
        }
    }

    static func permitsVoiceHandoff(
        didWake: Bool, hasLauncher: Bool, workingCount: Int, hiddenCount: Int, hasOutput: @autoclosure () -> Bool
    ) -> Bool {
        didWake && hasLauncher && workingCount > 0 && hiddenCount == workingCount && !hasOutput()
    }

    /// A pre-existing voice cursor can remain after a manual dismissal.
    /// Only a new, independently visible work window confirms submission.
    static func hasNewWorkingOverlay(
        _ overlays: [SkydiveStateMonitor.WorkingWindow], previous: Set<CGWindowID>,
        axWindows: [(frame: CGRect, hidden: Bool?)]
    ) -> Bool {
        guard !previous.contains(kCGNullWindowID) else { return false }
        return overlays.contains { overlay in
            guard overlay.layer != 102, overlay.id != kCGNullWindowID, !previous.contains(overlay.id) else {
                return false
            }
            let matches = axWindows.filter { matchesLauncherFrame($0.frame, candidates: [overlay.frame]) }
            return matches.count == 1 && matches.first?.hidden == false
        }
    }

    static func inspectOverlay(
        pid: pid_t, monitor: SkydiveStateMonitor, visible: SkydiveStateMonitor.VisibleWindows,
        windows: [AXUIElement]? = nil, didWake: Bool, fromClosed: Bool,
        checkingVisibleText: Bool = false,
        report: inout SkydiveEditorDiagnostics
    ) -> SkydiveLauncherOverlay {
        report.hasLauncherLayer = visible.snapshot.hasOnscreenLauncherLayer
        report.launcherFrameCount = visible.launcherFrames.count
        report.workingLayerCount = visible.working.count
        report.axWindowCount = windows?.count ?? 0
        guard !visible.working.isEmpty else { return .clear }
        let windows = windows ?? applicationWindows(pid: pid)
        report.axWindowCount = windows.count
        report.targetHasOutput = monitor.hasActiveOutput(pid: pid)
        report.hiddenWorkingLayerCount = hiddenWorkingCount(visible.working, windows: windows)
        let backdrops = visible.working.filter { $0.layer == 102 }
        report.backdropLayerCount = backdrops.count
        if visible.working.count == 1, let backdrop = backdrops.first {
            inspectBackdrop(pid: pid, frame: backdrop.frame, windows: windows, report: &report)
            if checkingVisibleText, !didWake, backdrop.id != kCGNullWindowID, report.hasSoleEmptyBackdrop {
                return .backdrop(backdrop.id)
            }
        }
        return SkydiveLauncherOverlay.classify(
            report, backdropID: backdrops.first?.id, didWake: didWake, fromClosed: fromClosed
        )
    }

    /// A layer number alone never distinguishes a backdrop from an active
    /// session. Require an exact display match and a uniquely identified,
    /// empty AXSystemDialog. An unavailable AXChildren read is not zero.
    private static func inspectBackdrop(
        pid: pid_t, frame: CGRect, windows: [AXUIElement], report: inout SkydiveEditorDiagnostics
    ) {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        report.backdropCoversDisplay = CGGetDisplaysWithRect(frame, 1, &display, &count) == .success
            && count == 1 && CGDisplayBounds(display) == frame
        guard report.backdropCoversDisplay == true else { return }
        let matches = windows.filter { copyFrame($0) == frame }
        guard matches.count == 1, let window = matches.first else { return }
        guard let role = copyStringAttribute(window, attribute: kAXRoleAttribute as CFString),
              let subrole = copyStringAttribute(window, attribute: kAXSubroleAttribute as CFString)
        else { return }
        report.backdropIsDialog = role == kAXWindowRole as String && subrole == kAXSystemDialogSubrole as String
        guard report.backdropIsDialog == true else { return }

        var focused: AnyObject?
        let status = AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString, &focused
        )
        guard status == .success || status == .attributeUnsupported || status == .noValue else { return }
        report.backdropFocused = asAXElement(focused).map { CFEqual($0, window) }
        var childCount: CFIndex = 0
        var children: AnyObject?
        let countStatus = AXUIElementGetAttributeValueCount(window, kAXChildrenAttribute as CFString, &childCount)
        let arrayStatus = AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &children)
        report.backdropChildCountStatus = countStatus.rawValue
        report.backdropChildrenStatus = arrayStatus.rawValue
        if countStatus == .success { report.backdropChildCount = childCount }
        report.backdropVerified = report.backdropFocused != true && countStatus == .success && childCount == 0
            && arrayStatus == .success && (children as? [AXUIElement])?.isEmpty == true
    }

    private static func copyElementAttribute(_ element: AXUIElement, _ attribute: CFString) -> AXUIElement? {
        var ref: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
        return asAXElement(ref)
    }

    static func hasOtherKeyWindow(
        pid: pid_t, expected: CGWindowID, visible: SkydiveStateMonitor.VisibleWindows
    ) -> Bool {
        guard let window = copyElementAttribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString)
        else { return false }
        return copyFrame(window).flatMap(visible.launcherID(matching:)) != expected
    }

    private static func copyFrame(_ window: AXUIElement) -> CGRect? {
        let values = attributes(window, [kAXPositionAttribute, kAXSizeAttribute])
        var position = CGPoint.zero
        guard let ref = values[kAXPositionAttribute], CFGetTypeID(ref) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(ref, to: AXValue.self), .cgPoint, &position),
              let size = asSize(values[kAXSizeAttribute])
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    private static func copyAXWindows(appElement: AXUIElement) -> [AXUIElement]? {
        var windowsRef: AnyObject?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success else {
            return nil
        }
        return windowsRef as? [AXUIElement]
    }

    private static func findElementDFS(
        _ element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        budget: inout Int,
        predicate: (AXUIElement) -> Bool
    ) -> AXUIElement? {
        guard budget > 0 else { return nil }
        budget -= 1

        if predicate(element) {
            return element
        }
        var childrenRef: AnyObject?
        let status = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef)
        if status == .attributeUnsupported || status == .noValue { return nil }
        guard status == .success, let children = childrenRef as? [AXUIElement],
              depth < maxDepth || children.isEmpty else {
            // Never claim uniqueness after skipping a subtree or losing AX.
            budget = 0
            return nil
        }

        for child in children {
            if let found = findElementDFS(
                child,
                depth: depth + 1,
                maxDepth: maxDepth,
                budget: &budget,
                predicate: predicate
            ) {
                return found
            }
            if budget <= 0 { break }
        }
        return nil
    }

    private static func isEditableTextRole(_ element: AXUIElement) -> Bool {
        let values = attributes(element, [kAXRoleAttribute, kAXEnabledAttribute, "AXHidden", "AXEditable", kAXSizeAttribute])
        guard values[kAXRoleAttribute] as? String == kAXTextAreaRole,
              let size = asSize(values[kAXSizeAttribute]), isUsableTextAreaSize(size) else { return false }
        return values[kAXEnabledAttribute] as? Bool != false && values["AXHidden"] as? Bool != true
            && values["AXEditable"] as? Bool != false
    }

    private static func isButton(_ element: AXUIElement, includeDisabled: Bool = false) -> Bool {
        guard copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) == kAXButtonRole else { return false }
        let values = attributes(element, ["AXHidden", kAXEnabledAttribute, kAXSizeAttribute])
        guard values["AXHidden"] as? Bool != true,
              includeDisabled || values[kAXEnabledAttribute] as? Bool != false else { return false }
        if let size = asSize(values[kAXSizeAttribute]), (size.width < 4 || size.height < 4) {
            return false
        }
        return true
    }

    private static func isVoiceActiveElement(_ element: AXUIElement) -> Bool {
        let role = copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
        if role == (kAXTextAreaRole as String) || role == (kAXTextFieldRole as String) {
            return false
        }
        guard copyBoolAttribute(element, attribute: "AXHidden" as CFString) != true else {
            return false
        }
        return elementLabels(element).contains(where: matchesVoiceActiveLabel)
    }

    /// The structural probe never requests AXValue or AXSelectedText.
    static func hasOnlyExpandLabels(_ labels: [String]) -> Bool {
        let names = labels.filter { !$0.isEmpty }
        return !names.isEmpty && names.allSatisfy(matchesExpandVoiceButtonLabel)
    }

    /// A stale AXHelp on a transitioning microphone control is insufficient.
    static func hasOnlySendLabels(_ labels: [String]) -> Bool {
        let names = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return names.contains(where: matchesSendButtonLabel) && names.allSatisfy {
            matchesSendButtonLabel($0) || $0 == "send" || $0 == "发送"
        }
    }

    private static func buttonLabels(_ button: AXUIElement) -> [String] {
        attributes(button, [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute, "AXLabel"])
            .values.compactMap { $0 as? String }
    }

    private static func elementLabels(_ element: AXUIElement) -> [String] {
        let attrs: [CFString] = [
            kAXDescriptionAttribute as CFString,
            kAXTitleAttribute as CFString,
            kAXValueAttribute as CFString,
            kAXHelpAttribute as CFString,
            "AXLabel" as CFString,
        ]
        var labels: [String] = []
        for attr in attrs {
            if let str = copyStringAttribute(element, attribute: attr), !str.isEmpty {
                labels.append(str)
            }
        }
        return labels
    }

    private static func copyStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var ref: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else {
            return nil
        }
        return ref as? String
    }

    private static func copyBoolAttribute(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var ref: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else {
            return nil
        }
        return (ref as? NSNumber)?.boolValue
    }

    /// AX accesses cross the process boundary. Batch independent metadata
    /// from one control, never reuse it across polls or include editor text.
    static func attributes(_ element: AXUIElement, _ names: [String]) -> [String: AnyObject] {
        var values: CFArray?
        var result: [String: AnyObject] = [:]
        if AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values) == .success,
           let entries = values as? [AnyObject], entries.count == names.count {
            for (name, entry) in zip(names, entries) {
                let type = CFGetTypeID(entry)
                if type == CFNullGetTypeID() { continue }
                if type == AXValueGetTypeID(), AXValueGetType(unsafeDowncast(entry, to: AXValue.self)) == .axError {
                    continue
                }
                result[name] = entry
            }
            return result
        }
        // Some accessibility providers only implement single-attribute reads.
        for name in names {
            var ref: AnyObject?
            if AXUIElementCopyAttributeValue(element, name as CFString, &ref) == .success { result[name] = ref }
        }
        return result
    }

    private static func asSize(_ ref: AnyObject?) -> CGSize? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(ref, to: AXValue.self)
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else {
            return nil
        }
        return size
    }

    private static func asAXElement(_ object: AnyObject?) -> AXUIElement? {
        guard let object, CFGetTypeID(object) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(object, to: AXUIElement.self)
    }
}
