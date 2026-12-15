import AppKit
import CoreGraphics

extension SkydiveIdleBar {
    /// Only an unmounted, passive surface can need a reveal click.
    /// All microphone requests use a specific accessibility action.
    struct Pointer {
        private static let inputs: [CGEventType] = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
            .keyDown, .keyUp, .flagsChanged, .tabletPointer
        ]
        private static var counters: [UInt32] {
            inputs.map { CGEventSource.counterForEventType(.hidSystemState, eventType: $0) }
        }
        private static var free: Bool {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            return flags.intersection([.maskShift, .maskAlternate, .maskCommand, .maskControl, .maskSecondaryFn]).isEmpty
                && ![CGMouseButton.left, .right, .center].contains {
                    CGEventSource.buttonState(.combinedSessionState, button: $0)
                }
        }
        private let origin: CGPoint
        private let front: pid_t
        private let counts: [UInt32]

        init?() {
            guard Self.free,
                  Self.inputs.allSatisfy({
                    CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) >= 0.2
                  }),
                  let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  let origin = CGEvent(source: nil)?.location else { return nil }
            self.front = front
            self.origin = origin
            counts = Self.counters
        }

        private func stillAt(_ point: CGPoint) -> Bool {
            guard Self.free, counts == Self.counters, let current = CGEvent(source: nil)?.location else { return false }
            return abs(current.x - point.x) < 1 && abs(current.y - point.y) < 1
        }

        var remainedStill: Bool { stillAt(origin) }

        var unchanged: Bool {
            remainedStill && NSWorkspace.shared.frontmostApplication?.processIdentifier == front
        }

        func reveal(_ surface: Surface, scope: SkydiveReceiptObservation, check: () throws -> Void) async throws {
            let target = surface.center
            guard CGPreflightPostEventAccess(), unchanged, surface.isExposed,
                  let source = CGEventSource(stateID: .privateState),
                  let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                                     mouseCursorPosition: target, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                                   mouseCursorPosition: target, mouseButton: .left) else { throw unavailable }
            source.localEventsSuppressionInterval = 0
            for event in [down, up] {
                event.flags = []
                event.setIntegerValueField(.mouseEventClickState, value: 1)
                event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(surface.pid))
                event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(surface.windowID))
                event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(surface.windowID))
            }
            try check()
            guard unchanged, scope.beginIdleBarReveal(),
                  CGWarpMouseCursorPosition(target) == .success else { throw unavailable }
            defer {
                if stillAt(target) { _ = CGWarpMouseCursorPosition(origin) }
            }
            try check()
            guard surface.isExposed, NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                  stillAt(target) else { throw unavailable }
            try Task.checkCancellation()
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
            try await Task.sleep(for: .milliseconds(40))
        }
    }
}

private extension SkydiveIdleBar.Surface {
    var isExposed: Bool {
        guard SkydiveAccessibilityHelper.hitIdleBar(self),
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        for row in rows {
            guard let layer = (row[kCGWindowLayer as String] as? NSNumber)?.int32Value,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary else { return false }
            if layer == CGWindowLevelForKey(.cursorWindow) { continue }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(bounds, &rect) else { return false }
            if !rect.contains(center) || (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 0 { continue }
            return layer == 104 && (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
                && (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID
                && SkydiveAccessibilityHelper.matchesLauncherFrame(frame, candidates: [rect])
        }
        return false
    }
}
