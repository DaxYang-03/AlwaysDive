import AppKit
import ApplicationServices

/// A single foreground handoff for the confirmed voice composer. Activation
/// never opens the app, chooses a window, or authorizes an input event.
@MainActor
final class SkydiveActivation {
    private let previous = NSWorkspace.shared.frontmostApplication
    private var request: (pid: pid_t, window: CGWindowID, interaction: SkydiveIdleBar.Interaction)?

    nonisolated static func focused(
        pid: pid_t, frontmost: pid_t?, active: Bool, systemFocused: pid_t?, canPost: Bool
    ) -> Bool {
        pid > 0 && pid == frontmost && active && pid == systemFocused && canPost
    }

    nonisolated static func canRestore(
        pid: pid_t, previous: pid_t, previousTerminated: Bool, requested: Bool,
        stillFocused: Bool, userIntervened: Bool, samePanel: Bool
    ) -> Bool {
        pid > 0 && previous > 0 && previous != pid && !previousTerminated && requested
            && stillFocused && !userIntervened && samePanel
    }

    private nonisolated static func isFocused(_ pid: pid_t) -> Bool {
        var value: CFTypeRef?
        var owner: pid_t = 0
        guard AXUIElementCopyAttributeValue(
            AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &value
        ) == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID(),
              AXUIElementGetPid(unsafeDowncast(value, to: AXUIElement.self), &owner) == .success else { return false }
        return focused(pid: pid, frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                       active: NSRunningApplication(processIdentifier: pid)?.isActive == true,
                       systemFocused: owner, canPost: CGPreflightPostEventAccess())
    }

    nonisolated static func check(_ pid: pid_t) throws {
        guard isFocused(pid) else { throw SkydiveIdleBar.userControl }
    }

    func acquire(
        pid: pid_t, windowID: CGWindowID?, interaction: SkydiveIdleBar.Interaction,
        deadline: ContinuousClock.Instant?
    ) async throws {
        let limit = ContinuousClock.now + .milliseconds(550)
        let end = min(deadline ?? limit, limit)
        try interaction.check()
        guard request == nil, let windowID, let target = NSRunningApplication(processIdentifier: pid),
              !target.isTerminated, CGPreflightPostEventAccess(), ContinuousClock.now < end else {
            throw SkydiveBridgeError.injectionFailed("无法确认 Skydive 的前台输入权限，未发送")
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if front != pid {
            guard let previous, front == previous.processIdentifier, !previous.isTerminated else {
                throw SkydiveIdleBar.userControl
            }
            request = (pid, windowID, interaction)
            // The return value does not tell us which responder now has focus.
            _ = target.activate(options: [])
        }
        repeat {
            try interaction.check()
            if Self.isFocused(pid) { return }
            if let current = NSWorkspace.shared.frontmostApplication?.processIdentifier,
               current != pid && current != previous?.processIdentifier { throw SkydiveIdleBar.userControl }
            try await Task.sleep(until: min(.now + .milliseconds(30), end), clock: .continuous)
        } while ContinuousClock.now < end
        throw SkydiveBridgeError.injectionFailed("未能确认 Skydive 已在前台，未发送")
    }

    func restore(using monitor: SkydiveStateMonitor) async {
        guard let previous, let request, monitor.runningPID() == request.pid else { return }
        let visible = monitor.inspectWindows(for: request.pid)
        let samePanel = visible.querySucceeded && visible.launcherIDs.contains(request.window)
            && visible.launcherIDs.count <= 2 && !visible.snapshot.hasOnscreenAuxiliaryPanel
            && visible.working.allSatisfy { $0.layer == 102 } && !monitor.hasActiveOutput(pid: request.pid)
            && !SkydiveAccessibilityHelper.hasOtherKeyWindow(
                pid: request.pid, expected: request.window, visible: visible
            )
        guard Self.canRestore(
            pid: request.pid, previous: previous.processIdentifier, previousTerminated: previous.isTerminated,
            requested: true, stillFocused: Self.isFocused(request.pid),
            userIntervened: request.interaction.interrupted, samePanel: samePanel
        ) else { return }
        _ = previous.activate(options: [])
        let end = ContinuousClock.now + .milliseconds(180)
        while !Task.isCancelled, ContinuousClock.now < end,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == request.pid {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }
}
