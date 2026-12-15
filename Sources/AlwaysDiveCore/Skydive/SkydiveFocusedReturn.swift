import ApplicationServices
import CoreGraphics
import Foundation
import OSLog

/// A composer can expose only microphone and stop buttons. Never
/// press either control or the editor itself. This action has no wake, focus,
/// selection, text insertion or retry capability. Its caller owns the write.
enum SkydiveFocusedReturn {
    typealias Block = SkydiveSubmissionBlock

    private static let log = Logger(subsystem: "com.alwaysdive.app", category: "SkydiveDelivery")
    private enum Check: String {
        case buttonState, hideGroup, voiceLabel, extraControl, interactiveNode, usageGroup, microphone
    }

    /// The same verified editor can finish connecting, or return to text
    /// on its own. A new connection never inherits a previous text session.
    enum Mode: Equatable {
        case connecting, speaking, typing, muted

        func accepts(_ next: Mode?, requireSpeaking: Bool = false) -> Bool {
            guard let next, self != .muted, next != .muted else { return false }
            if requireSpeaking { return self == .speaking && next == .speaking }
            return next == self || next == .typing || (self == .connecting && next == .speaking)
        }
    }

    /// In a resting text panel, Skydive reports the window itself as the
    /// focused element. A different button, window, or field is never ours.
    enum TextFocus: Equatable {
        case editor, restingWindow, blocked

        static func resolve(
            fieldFocused: Bool?, windowMatches: Bool, elementIsField: Bool,
            elementIsWindow: Bool, settable: Bool
        ) -> Self {
            guard windowMatches else { return .blocked }
            if fieldFocused == true, elementIsField, !elementIsWindow { return .editor }
            if fieldFocused == false, !elementIsField, elementIsWindow, settable { return .restingWindow }
            return .blocked
        }
    }

    static func textFocus(pid: pid_t, window: AXUIElement, editor: AXUIElement) -> TextFocus {
        guard owned(window, by: pid), owned(editor, by: pid), inputBlock(editor) == nil,
              equals(attribute(editor, kAXWindowAttribute as CFString), window) else { return .blocked }
        let app = SkydiveAccessibilityHelper.attributes(
            AXUIElementCreateApplication(pid), [kAXFocusedUIElementAttribute, kAXFocusedWindowAttribute]
        )
        let focused = app[kAXFocusedUIElementAttribute]
        let fieldFocused = attribute(editor, kAXFocusedAttribute as CFString) as? Bool
        var flag = DarwinBoolean(false)
        let settable = fieldFocused == false
            && AXUIElementIsAttributeSettable(editor, kAXFocusedAttribute as CFString, &flag) == .success
            && flag.boolValue
        return TextFocus.resolve(
            fieldFocused: fieldFocused, windowMatches: equals(app[kAXFocusedWindowAttribute], window),
            elementIsField: equals(focused, editor), elementIsWindow: equals(focused, window), settable: settable
        )
    }

    /// Return a microphone action only after checking the full composer.
    /// This never returns a stop or cancel button as an action target.
    static func composerMode(
        to pid: pid_t, window: AXUIElement, editor: AXUIElement, windows: [AXUIElement]? = nil,
        checkingIdleBar: Bool = false, idleClose: AXUIElement? = nil,
        startVoice: ((AXUIElement) -> Void)? = nil, requireSpeaking: Bool = false
    ) -> Mode? {
        var result: Mode?
        guard controlBlock(
            to: pid, window: window, editor: editor, windows: windows,
            checkingIdleBar: checkingIdleBar, idleClose: idleClose,
            startVoice: startVoice, requireSpeaking: requireSpeaking, capture: { result = $0 }
        ) == nil
        else { return nil }
        return result
    }

    /// Distinguish explicit changes from a failed AX read. Only the latter
    /// can recover, and it always restarts the stable-focus interval.
    static func focusBlock(to pid: pid_t, window: AXUIElement, editor: AXUIElement) -> Block? {
        guard pid > 0, owned(window, by: pid), owned(editor, by: pid) else { return .targetChanged }
        let app = AXUIElementCreateApplication(pid)
        let field = SkydiveAccessibilityHelper.attributes(
            editor, [kAXFocusedAttribute, kAXWindowAttribute, kAXRoleAttribute, "AXHidden"]
        )
        let focused = field[kAXFocusedAttribute] as? Bool
        if focused == false { return .lostFocus }
        let application = SkydiveAccessibilityHelper.attributes(app, [kAXFocusedUIElementAttribute, kAXFocusedWindowAttribute])
        let element = application[kAXFocusedUIElementAttribute]
        let currentWindow = application[kAXFocusedWindowAttribute]
        let owner = field[kAXWindowAttribute]
        if let element, !equals(element, editor) { return .wrongFocusedEditor }
        if let currentWindow, !equals(currentWindow, window) { return .wrongFocusedWindow }
        if let owner, !equals(owner, window) { return .wrongOwner }
        guard focused == true, element != nil, currentWindow != nil, owner != nil,
              let role = field[kAXRoleAttribute] as? String else { return .inaccessibleFocus }
        guard role == kAXTextAreaRole as String else { return .editorMissing }
        if let problem = inputBlock(editor) { return problem }
        if (attribute(window, "AXHidden" as CFString) as? Bool) == true { return .windowHidden }
        if field["AXHidden"] as? Bool == true { return .editorHidden }
        var node = editor
        for _ in 0..<12 {
            guard let parent = attribute(node, kAXParentAttribute as CFString),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { return .inaccessibleFocus }
            if CFEqual(parent, window) { return nil }
            if CFEqual(parent, node) { return .wrongAncestor }
            node = unsafeDowncast(parent, to: AXUIElement.self)
        }
        return .wrongAncestor
    }

    static func controlBlock(
        to pid: pid_t, window: AXUIElement, editor: AXUIElement, windows: [AXUIElement]? = nil,
        checkingIdleBar: Bool = false, idleClose: AXUIElement? = nil,
        startVoice: ((AXUIElement) -> Void)? = nil, requireSpeaking: Bool = false,
        capture: ((Mode) -> Void)? = nil
    ) -> Block? {
        guard let windows = windows ?? (attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString) as? [AXUIElement]),
              let actions = actionNames(editor) else { return .incompleteTree }
        if actions.contains(kAXConfirmAction as String) { return .confirmAction }
        return inspectControls(
            windows, pid: pid, window: window, editor: editor, expand: nil,
            checkingIdleBar: checkingIdleBar, idleClose: idleClose,
            startVoice: startVoice, requireSpeaking: requireSpeaking, capture: capture
        )
    }

    /// Returning means the two events were posted, not that Skydive accepted
    /// the request. Nothing after keyDown can throw or schedule another action.
    static func post(
        to pid: pid_t, window: AXUIElement, editor: AXUIElement, expected: String, windows: [AXUIElement],
        initialMode: Mode?, requireSpeaking: Bool = false, beforePosting: () throws -> Void
    ) throws {
        try Task.checkCancellation()
        guard !expected.isEmpty else { throw Block.changedText }
        if let block = focusBlock(to: pid, window: window, editor: editor) { throw block }
        if let initialMode {
            var mode: Mode?
            if let block = controlBlock(
                to: pid, window: window, editor: editor, windows: windows,
                requireSpeaking: requireSpeaking, capture: { mode = $0 }
            ) { throw block }
            guard initialMode.accepts(mode, requireSpeaking: requireSpeaking) else { throw Block.activeSession }
        } else if let block = controlBlock(to: pid, window: window, editor: editor, windows: windows) {
            throw block
        }
        let sendReturn = try targetedKey(36, pid: pid)
        try beforePosting()
        if let block = focusBlock(to: pid, window: window, editor: editor) { throw block }
        let value = attribute(editor, kAXValueAttribute as CFString) as? String
        guard let value else { throw Block.unreadableText }
        guard value.utf8.elementsEqual(expected.utf8) else { throw Block.changedText }
        if requireSpeaking {
            try SkydiveActivation.check(pid)
        }
        try Task.checkCancellation()
        try SkydiveReceiptObservation.current?.beginSubmission()
        sendReturn()
    }

    private static func targetedKey(_ code: CGKeyCode, pid: pid_t) throws -> () -> Void {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        else { throw Block.eventUnavailable }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
            event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        }
        return {
            down.postToPid(pid)
            up.postToPid(pid)
        }
    }

    /// NSTextView can omit AXEnabled. A writable text attribute, a successful
    /// write and an exact readback are still required for this focused editor.
    private static func inputBlock(_ editor: AXUIElement) -> Block? {
        var enabled: AnyObject?
        let status = AXUIElementCopyAttributeValue(editor, kAXEnabledAttribute as CFString, &enabled)
        let writable = [kAXSelectedTextAttribute as CFString, kAXValueAttribute as CFString].contains { name in
            var flag = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(editor, name, &flag) == .success && flag.boolValue
        }
        if acceptsInput(status: status, enabled: enabled as? Bool, writable: writable) { return nil }
        if status == .success, (enabled as? Bool) == false { return .editorDisabled }
        return writable ? .inaccessibleFocus : .editorNotWritable
    }

    static func acceptsInput(status: AXError, enabled: Bool?, writable: Bool) -> Bool {
        guard writable else { return false }
        if status == .success { return enabled == true }
        return status == .attributeUnsupported || status == .noValue
    }

    /// Use the same bounded control inventory before expanding and before
    /// Return. A companion window must never contribute an interactive target.
    static func hasOnlyExpandControl(
        _ button: AXUIElement, pid: pid_t, window: AXUIElement, windows: [AXUIElement]
    ) -> Bool {
        guard (attribute(button, kAXEnabledAttribute as CFString) as? Bool) == true,
              equals(attribute(button, kAXWindowAttribute as CFString), window),
              actionNames(button)?.contains(kAXPressAction as String) == true else { return false }
        return inspectControls(windows, pid: pid, window: window, editor: nil, expand: button) == nil
    }

    static func isFoldedDecoration(role: String, actions: [String], leaf: Bool) -> Bool {
        leaf && actions.isEmpty && ["AXUnknown", "AXStaticText", "AXImage"].contains(role)
    }

    static func isExpandButton(_ metadata: [String: AnyObject]) -> Bool {
        guard let name = metadata[kAXDescriptionAttribute] as? String,
              SkydiveAccessibilityHelper.matchesExpandVoiceButtonLabel(name) else { return false }
        // Help is optional. Every label that is present must agree with
        // the primary description, including during a SwiftUI transition.
        let keys = [kAXDescriptionAttribute, kAXHelpAttribute, "AXLabel", kAXTitleAttribute]
        return SkydiveAccessibilityHelper.hasOnlyExpandLabels(keys.compactMap { metadata[$0] as? String })
    }

    /// A collapsed voice panel also has a circular Expand affordance. Only
    /// the unique Expand paired with Stop in the command bar is eligible.
    /// Button positions, sizes and AX enumeration order are irrelevant.
    static func pairedExpand(
        _ candidates: [AXUIElement], pid: pid_t, window: AXUIElement, windows: [AXUIElement]
    ) -> AXUIElement? {
        guard candidates.count == 2, !CFEqual(candidates[0], candidates[1]),
              equals(attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString), window)
        else { return nil }
        var stop: AXUIElement?
        var groups: [AXUIElement] = []
        var decoration: [AXUIElement] = []
        var sawSlowConnection = false
        var count = 0
        var budget = 160
        for root in windows {
            let main = CFEqual(window, root)
            guard owned(root, by: pid), noDefaultButton(root),
                  var nodes = children(root, requireList: true) else { return nil }
            while let node = nodes.popLast() {
                budget -= 1
                guard budget >= 0, owned(node, by: pid),
                      let role = attribute(node, kAXRoleAttribute as CFString) as? String,
                      let actions = actionNames(node),
                      let nested = children(node, requireList: role == "AXGroup") else { return nil }
                switch role {
                case "AXGroup" where actions.isEmpty:
                    if main { groups.append(node) }
                    nodes.append(contentsOf: nested)
                case _ where main && isFoldedDecoration(role: role, actions: actions, leaf: nested.isEmpty):
                    decoration.append(node)
                case "AXButton" where main && nested.isEmpty && actions == [kAXPressAction as String]:
                    let values = SkydiveAccessibilityHelper.attributes(node, [
                        kAXWindowAttribute, kAXEnabledAttribute, "AXHidden", kAXDescriptionAttribute,
                        kAXHelpAttribute, "AXLabel", kAXTitleAttribute
                    ])
                    guard equals(values[kAXWindowAttribute], window), values[kAXEnabledAttribute] as? Bool == true,
                          values["AXHidden"] as? Bool != true, let label = values[kAXDescriptionAttribute] as? String
                    else { return nil }
                    if candidates.contains(where: { CFEqual($0, node) }) {
                        guard isExpandButton(values) else { return nil }
                        count += 1
                    } else if SkydiveAccessibilityHelper.voiceControl(label) == "stop skydive",
                              voiceButtonName(values) == "stop skydive" {
                        guard stop == nil else { return nil }
                        stop = node
                    } else {
                        guard !sawSlowConnection, inlineNotice(node, metadata: values, pid: pid) != nil else {
                            return nil
                        }
                        sawSlowConnection = true
                    }
                default: return nil
                }
            }
        }
        // SwiftUI changes its wrapper depth while connecting. Identify the
        // two distinct groups by their direct controls, never by visual order.
        func controls(in group: AXUIElement) -> [AXUIElement]? {
            guard groups.contains(where: { CFEqual($0, group) }),
                  let direct = children(group, requireList: true) else { return nil }
            return direct.filter { node in !decoration.contains(where: { CFEqual($0, node) }) }
        }
        guard count == 2, let stop, let bar = parent(stop), let barItems = controls(in: bar), barItems.count == 2,
              let paired = candidates.first(where: { equals(parent($0), bar) }),
              barItems.contains(where: { CFEqual($0, paired) }), barItems.contains(where: { CFEqual($0, stop) }),
              let other = candidates.first(where: { !CFEqual($0, paired) }),
              let circle = parent(other), !CFEqual(circle, bar),
              let single = controls(in: circle), single.count == 1, CFEqual(single[0], other) else { return nil }
        return paired
    }

    /// Window count, pixel size, decoration roles and the localized help text
    /// are not identity checks. Inspect the actual editor and competing actions.
    private static func inspectControls(
        _ windows: [AXUIElement], pid: pid_t, window: AXUIElement, editor: AXUIElement?, expand: AXUIElement?,
        checkingIdleBar: Bool = false, idleClose: AXUIElement? = nil,
        startVoice: ((AXUIElement) -> Void)? = nil, requireSpeaking: Bool = false,
        capture: ((Mode) -> Void)? = nil
    ) -> Block? {
        // Record the failing observation, not a later re-scan of a changing UI.
        // Only internal codes reach the system log, never AX text or geometry.
        func refused(_ check: Check, _ reason: Block = .unknownButton) -> Block {
            if requireSpeaking {
                log.notice("Voice controls refused: \(reason.rawValue, privacy: .public) at \(check.rawValue, privacy: .public)")
            }
            return reason
        }
        guard windows.contains(where: { CFEqual($0, window) }) else { return .windowUnavailable }
        var buttons: [(name: String, element: AXUIElement)] = []
        var editorScroll: AXUIElement?
        var editorCount = 0
        var expandCount = 0
        var usageGroup: AXUIElement?
        var sawSlowConnection = false
        var placeholderGroup: AXUIElement?
        var hideGroup: AXUIElement?
        var remaining = 300
        for root in windows {
            let main = CFEqual(root, window)
            guard owned(root, by: pid) else { return .targetChanged }
            // The launcher monitor independently validates every CG work layer.
            // A verified hidden surface is not an alternate keyboard target.
            if !main, expand == nil, (attribute(root, "AXHidden" as CFString) as? Bool) == true { continue }
            guard (attribute(root, kAXRoleAttribute as CFString) as? String) == kAXWindowRole as String else {
                return .ambiguousWindow
            }
            guard noDefaultButton(root) else { return .defaultButton }
            guard var nodes = children(root, requireList: true) else { return .incompleteTree }
            while let node = nodes.popLast() {
                remaining -= 1
                guard remaining >= 0, let role = attribute(node, kAXRoleAttribute as CFString) as? String else {
                    return .incompleteTree
                }
                guard owned(node, by: pid) else { return .targetChanged }
                if !main && expand != nil && role != "AXGroup" { return .otherWindowAction }
                switch role {
                case "AXTextArea":
                    guard let editor, main, CFEqual(node, editor) else { return .multipleEditors }
                    editorCount += 1
                case "AXButton":
                    guard main else { return .otherWindowAction }
                    if let expand {
                        guard CFEqual(node, expand) else { return .unknownButton }
                        expandCount += 1
                    } else {
                        let metadata = SkydiveAccessibilityHelper.attributes(node, [
                            kAXEnabledAttribute, "AXHidden", kAXWindowAttribute, kAXDescriptionAttribute,
                            "AXLabel", kAXTitleAttribute, kAXHelpAttribute
                        ])
                        let actions = actionNames(node)
                        if requireSpeaking, metadata[kAXWindowAttribute] == nil || metadata[kAXEnabledAttribute] == nil
                            || actions == nil || metadata[kAXDescriptionAttribute] == nil { return .incompleteTree }
                        guard equals(metadata[kAXWindowAttribute], window) else { return .wrongOwner }
                        guard metadata[kAXEnabledAttribute] as? Bool == true, metadata["AXHidden"] as? Bool != true,
                              actions == [kAXPressAction as String] else { return refused(.buttonState) }
                        if idleClose.map({ CFEqual($0, node) }) == true ||
                            (requireSpeaking && (metadata[kAXDescriptionAttribute] as? String).map(SkydiveIdleBar.isHideLabel) == true) {
                            // A separate, single-action sibling of the composer.
                            // Never treat the microphone's Stop as the hover X.
                            guard (checkingIdleBar || requireSpeaking), hideGroup == nil,
                                  SkydiveIdleBar.isHideButton(
                                    description: metadata[kAXDescriptionAttribute] as? String,
                                    help: metadata[kAXHelpAttribute] as? String,
                                    otherLabels: [kAXTitleAttribute, "AXLabel"].compactMap { metadata[$0] as? String }
                                  ), children(node, requireList: true)?.isEmpty == true,
                                  let group = parent(node), owned(group, by: pid),
                                  attribute(group, kAXRoleAttribute as CFString) as? String == "AXGroup",
                                  actionNames(group)?.isEmpty == true,
                                  let only = children(group), only.count == 1, CFEqual(only[0], node)
                            else { return refused(.hideGroup) }
                            hideGroup = group
                        } else if let name = voiceButtonName(metadata) {
                            if capture != nil {
                                guard let label = metadata[kAXDescriptionAttribute] as? String,
                                      SkydiveAccessibilityHelper.voiceControl(label) == name else { return refused(.voiceLabel) }
                            }
                            buttons.append((name, node))
                        } else {
                            guard !checkingIdleBar,
                                  let hint = inlineNotice(node, metadata: metadata, pid: pid,
                                                          usageWindow: capture == nil ? nil : window) else {
                                if requireSpeaking, hasConflictingLabels(metadata) {
                                    return refused(.voiceLabel, .conflictingLabels)
                                }
                                return refused(.extraControl)
                            }
                            // Both status lines can be visible during one
                            // connection. Neither is an action for delivery.
                            if hint.usage {
                                guard usageGroup == nil else { return refused(.usageGroup) }
                                usageGroup = hint.group
                            } else {
                                guard !sawSlowConnection else { return refused(.extraControl) }
                                sawSlowConnection = true
                            }
                        }
                    }
                case "AXTextField", "AXComboBox", "AXSearchField": return .multipleEditors
                case "AXSheet", "AXDialog", "AXPopover", "AXMenu", "AXMenuItem": return .otherWindowAction
                default:
                    guard let actions = actionNames(node),
                          let nested = children(node, requireList: !main && role == "AXGroup") else {
                        return .incompleteTree
                    }
                    let ownsEditor = role == "AXScrollArea" && main && nested.count == 1 && editor.map {
                        CFEqual(nested[0], $0) && equals(attribute($0, kAXParentAttribute as CFString), node)
                            && equals(attribute(node, kAXWindowAttribute as CFString), window)
                    } == true
                    if ownsEditor { editorScroll = node }
                    if checkingIdleBar {
                        switch role {
                        case "AXGroup" where actions.isEmpty: break
                        case "AXUnknown" where main && actions.isEmpty && nested.isEmpty: break
                        case "AXScrollArea" where ownsEditor: break
                        case "AXStaticText" where main && nested.isEmpty && actions.isEmpty:
                            let labels = SkydiveAccessibilityHelper.attributes(node, [
                                kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute, "AXLabel", kAXHelpAttribute
                            ])
                            guard placeholderGroup == nil, let owner = parent(node),
                                  labels.values.allSatisfy({ value in
                                      guard let label = value as? String else { return false }
                                      return label.isEmpty || SkydiveIdleBar.matchesPlaceholder(label)
                                  }) else { return .activeSession }
                            placeholderGroup = owner
                        default: return .activeSession
                        }
                    }
                    guard passive(role: role, actions: actions, main: main, expanding: expand != nil,
                                  leaf: nested.isEmpty, ownsEditor: ownsEditor) else {
                        return main ? refused(.interactiveNode, .unknownAction) : .otherWindowAction
                    }
                    nodes.append(contentsOf: nested)
                }
            }
        }
        if expand != nil { return expandCount == 1 && editorCount == 0 ? nil : .ambiguousVoiceControls }
        guard editorCount == 1 else { return editorCount == 0 ? .editorMissing : .multipleEditors }
        let names = buttons.map(\.name)
        let muted = names.count == 2 && Set(names) == ["unmute microphone", "stop skydive"]
        guard isComposer(buttons: names, editorCount: editorCount) ||
              (muted && startVoice != nil && checkingIdleBar) else { return .ambiguousVoiceControls }
        if names.contains("cancel voice connection"), capture == nil { return .ambiguousVoiceControls }
        if capture != nil || names.contains("speak to skydive") || names.contains("cancel voice connection") {
            // Typing and connecting expose a microphone control and Stop.
            // Both must be part of the original editor's own control group.
            guard let scroll = editorScroll, let group = parent(scroll),
                  (attribute(group, kAXRoleAttribute as CFString) as? String) == "AXGroup",
                  buttons.allSatisfy({ equals(parent($0.element), group) }) else { return .otherWindowAction }
            if let placeholderGroup, !CFEqual(placeholderGroup, group) { return .activeSession }
            if let usageGroup {
                // A usage hint may outlive the connecting state. It is
                // never an action target or permission to start a session.
                guard names.contains("mute microphone") || names.contains("cancel voice connection"),
                      !CFEqual(usageGroup, group), let container = parent(group),
                      equals(parent(usageGroup), container) else { return refused(.usageGroup) }
            }
            if idleClose != nil || hideGroup != nil {
                guard let hideGroup, !CFEqual(hideGroup, group),
                      let container = parent(group), equals(parent(hideGroup), container) else {
                    return .activeSession
                }
            }
        }
        if let capture {
            let mode: Mode = names.contains("mute microphone") ? .speaking :
                (names.contains("cancel voice connection") ? .connecting : (muted ? .muted : .typing))
            if let startVoice, mode == .typing || mode == .muted {
                let label = mode == .typing ? "speak to skydive" : "unmute microphone"
                guard let button = buttons.first(where: { $0.name == label })?.element,
                      children(button)?.isEmpty == true else { return refused(.microphone) }
                startVoice(button)
            }
            capture(mode)
        }
        return nil
    }

    static func passive(
        role: String, actions: [String], main: Bool, expanding: Bool, leaf: Bool, ownsEditor: Bool = false
    ) -> Bool {
        if expanding {
            if role == "AXUnknown" { return main && actions.isEmpty && leaf }
            guard ["AXGroup", "AXImage", "AXStaticText", "AXScrollArea", "AXScrollBar"].contains(role) else {
                return false
            }
            return !actions.contains(kAXPressAction as String) && !actions.contains(kAXConfirmAction as String)
                && (main || actions.isEmpty)
        }
        guard !["AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXLink", "AXSlider"]
            .contains(role) else { return false }
        return actions.allSatisfy { action in
            switch action {
            case "AXShowMenu", "AXScrollToVisible": true
            case "AXScrollLeftByPage", "AXScrollRightByPage", "AXScrollUpByPage", "AXScrollDownByPage":
                main && ownsEditor && role == "AXScrollArea"
            default: false
            }
        }
    }

    static func isComposer(buttons: [String], editorCount: Int) -> Bool {
        guard editorCount == 1, buttons.count == 2 else { return false }
        let names = Set(buttons.compactMap(SkydiveAccessibilityHelper.voiceControl))
        return names == ["mute microphone", "stop skydive"] || names == ["speak to skydive", "stop skydive"]
            || names == ["cancel voice connection", "stop skydive"]
    }

    static func voiceButtonName(_ metadata: [String: AnyObject]) -> String? {
        var identified: String?
        for key in [kAXDescriptionAttribute, "AXLabel", kAXTitleAttribute] {
            guard let label = metadata[key] as? String,
                  !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            guard let name = SkydiveAccessibilityHelper.voiceControl(label),
                  identified == nil || identified == name else { return nil }
            identified = name
        }
        if let help = metadata[kAXHelpAttribute] as? String,
           !help.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           SkydiveAccessibilityHelper.voiceControl(help) != identified {
            return nil
        }
        return identified
    }

    private static func parent(_ element: AXUIElement) -> AXUIElement? {
        guard let ref = attribute(element, kAXParentAttribute as CFString),
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(ref, to: AXUIElement.self)
    }

    private static func isNoticeLabel(_ label: String) -> Bool {
        switch label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "dismiss slow connection", "关闭连接缓慢提示", "关闭网络连接缓慢提示": true
        default: false
        }
    }

    static func matchesSlowNotice(description: String?, help: String?, otherLabels: [String]) -> Bool {
        guard let description, let help, isNoticeLabel(description), isNoticeLabel(help) else { return false }
        return otherLabels.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isNoticeLabel($0) }
    }

    static func matchesUsageNotice(description: String?, help: String?, otherLabels: [String]) -> Bool {
        description == "Dismiss usage notice" && help == description && otherLabels.allSatisfy(\.isEmpty)
    }

    static func hasConflictingLabels(_ metadata: [String: AnyObject]) -> Bool {
        let labels = [kAXDescriptionAttribute, kAXHelpAttribute, kAXTitleAttribute, "AXLabel"]
            .compactMap { metadata[$0] as? String }.filter { !$0.isEmpty }
        guard labels.count > 1 else { return false }
        if labels.contains("Dismiss usage notice") { return labels.contains { $0 != "Dismiss usage notice" } }
        guard let name = labels.compactMap(SkydiveAccessibilityHelper.voiceControl).first else { return false }
        return labels.contains { SkydiveAccessibilityHelper.voiceControl($0) != name }
    }

    /// Read only the dismiss action's identity and the group's structure.
    /// The message is not read and no reference to its button is returned.
    private static func inlineNotice(
        _ button: AXUIElement, metadata: [String: AnyObject], pid: pid_t, usageWindow: AXUIElement? = nil
    ) -> (group: AXUIElement, usage: Bool)? {
        func passiveNode(_ element: AXUIElement, role: String) -> Bool {
            owned(element, by: pid) && (attribute(element, kAXRoleAttribute as CFString) as? String) == role
                && actionNames(element)?.isEmpty == true
        }
        let description = metadata[kAXDescriptionAttribute] as? String
        let help = metadata[kAXHelpAttribute] as? String
        let other = [kAXTitleAttribute, "AXLabel"].compactMap { metadata[$0] as? String }
        let usage = usageWindow != nil && matchesUsageNotice(description: description, help: help, otherLabels: other)
        guard usage || matchesSlowNotice(description: description, help: help, otherLabels: other),
           children(button, requireList: usage)?.isEmpty == true,
           let inner = parent(button), passiveNode(inner, role: "AXGroup"),
           let pair = children(inner), pair.count == 2, pair.contains(where: { CFEqual($0, button) }),
           let label = pair.first(where: { !CFEqual($0, button) }), passiveNode(label, role: "AXStaticText"),
           equals(parent(label), inner), children(label, requireList: usage)?.isEmpty == true,
           let outer = parent(inner), passiveNode(outer, role: "AXGroup"),
           let nested = children(outer), nested.count == 1, CFEqual(nested[0], inner)
        else { return nil }
        if usage, let usageWindow {
            guard (attribute(button, kAXFocusedAttribute as CFString) as? Bool) != true,
                  [inner, outer, label].allSatisfy({
                      equals(attribute($0, kAXWindowAttribute as CFString), usageWindow)
                  }) else { return nil }
        }
        return (outer, usage)
    }

    private static func noDefaultButton(_ window: AXUIElement) -> Bool {
        var ref: AnyObject?
        let status = AXUIElementCopyAttributeValue(window, kAXDefaultButtonAttribute as CFString, &ref)
        return status == .attributeUnsupported || status == .noValue
    }

    private static func children(_ node: AXUIElement, requireList: Bool = false) -> [AXUIElement]? {
        var ref: AnyObject?
        let status = AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &ref)
        if status == .success { return ref as? [AXUIElement] }
        guard status == .attributeUnsupported || status == .noValue else { return nil }
        if !requireList { return [] }
        // An unavailable child list does not prove the other panel is empty.
        var count: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(node, kAXChildrenAttribute as CFString, &count) == .success,
              count == 0 else { return nil }
        return []
    }

    private static func owned(_ element: AXUIElement, by pid: pid_t) -> Bool {
        var owner: pid_t = 0
        return AXUIElementGetPid(element, &owner) == .success && owner == pid
    }

    private static func actionNames(_ element: AXUIElement) -> [String]? {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return nil }
        return names as? [String]
    }

    private static func attribute(_ element: AXUIElement, _ key: CFString) -> AnyObject? {
        var ref: AnyObject?
        return AXUIElementCopyAttributeValue(element, key, &ref) == .success ? ref : nil
    }

    private static func equals(_ object: AnyObject?, _ expected: AXUIElement) -> Bool {
        guard let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return false }
        return CFEqual(object, expected)
    }
}
