import CoreGraphics
import Foundation

extension SkydiveEditorDiagnostics {
    var hasVerifiedBackdropEditor: Bool {
        backdropVerified && hasVerifiedVoiceEditor
    }

    var hasVerifiedVoiceEditor: Bool {
        hasVerifiedTextEditor && focused == true
    }

    /// A resting text panel can have the window itself as first responder.
    /// Verify ownership and writability before inspecting that relationship.
    var hasVerifiedTextEditor: Bool {
        hasLauncherLayer && launcherWindowsVerified
            && textAreaCount == 1 && usableTextAreaCount == 1
            && ownerMatches == true && ancestorMatches == true
            && (selectedTextWritable == true || valueWritable == true)
    }

    var hasSoleEmptyBackdrop: Bool {
        hasLauncherLayer && workingLayerCount == 1 && backdropLayerCount == 1
            && backdropCoversDisplay == true && backdropIsDialog == true && backdropFocused != true
            && backdropVerified && backdropChildCount == 0 && targetHasOutput == false
    }
}

/// The ordinary wake route treats every pre-existing layer as busy. A visible
/// text composer must prove its own control tree and empty background separately.
enum SkydiveLauncherOverlay: Equatable {
    case clear
    case hiddenVoice
    case mountingBackdrop(CGWindowID)
    case backdrop(CGWindowID)
    case blocked

    var backdropID: CGWindowID? {
        switch self {
        case .mountingBackdrop(let id), .backdrop(let id): return id
        default: return nil
        }
    }

    static func classify(
        _ report: SkydiveEditorDiagnostics, backdropID: CGWindowID?,
        didWake: Bool, fromClosed: Bool
    ) -> Self {
        guard report.workingLayerCount > 0 else { return .clear }
        if report.backdropLayerCount == 0 {
            return SkydiveAccessibilityHelper.permitsVoiceHandoff(
                didWake: didWake, hasLauncher: report.hasLauncherLayer,
                workingCount: report.workingLayerCount, hiddenCount: report.hiddenWorkingLayerCount,
                hasOutput: report.targetHasOutput != false
            ) ? .hiddenVoice : .blocked
        }
        // A full-screen backdrop may appear before either launcher panel.
        // Wait without acting while AX mounts it. A visible cursor, another
        // overlay, a dialog containing controls or a different PID stays busy.
        guard didWake, fromClosed, report.workingLayerCount == 1,
              let backdropID, backdropID != kCGNullWindowID, report.backdropCoversDisplay == true,
              report.backdropIsDialog != false, report.backdropFocused != true,
              (report.backdropChildCount ?? 0) == 0 else { return .blocked }
        // A startup sound may finish during the wake budget. No write or
        // press is permitted while output is active or not yet known.
        guard report.hasLauncherLayer, report.backdropVerified, report.targetHasOutput == false else {
            return .mountingBackdrop(backdropID)
        }
        return .backdrop(backdropID)
    }
}
