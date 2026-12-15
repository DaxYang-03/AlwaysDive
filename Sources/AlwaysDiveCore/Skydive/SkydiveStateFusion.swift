import CoreGraphics
import Foundation

/// Summary of Skydive's floating, composer, and overlay windows observed via CGWindowList.
public struct SkydiveWindowLayerSnapshot: Sendable, Equatable {
    /// True if any visible onscreen window at layer 104 (LauncherPanel / ComposerPanel) is present.
    public let hasOnscreenLauncherLayer: Bool
    /// True if any visible onscreen window at layer 102, 105, or 106 (overlays / agent cursor) is present.
    public let hasOnscreenWorkingLayer: Bool
    /// True if any other non-menubar visible floating/modal/overlay Skydive window is onscreen
    /// (for example layers 3, 8, 25 non-menubar, 101, 103, or > 106).
    public let hasOnscreenAuxiliaryPanel: Bool

    public init(
        hasOnscreenLauncherLayer: Bool = false,
        hasOnscreenWorkingLayer: Bool = false,
        hasOnscreenAuxiliaryPanel: Bool = false
    ) {
        self.hasOnscreenLauncherLayer = hasOnscreenLauncherLayer
        self.hasOnscreenWorkingLayer = hasOnscreenWorkingLayer
        self.hasOnscreenAuxiliaryPanel = hasOnscreenAuxiliaryPanel
    }

    public var hasAnyActiveUIWindow: Bool {
        hasOnscreenLauncherLayer || hasOnscreenWorkingLayer || hasOnscreenAuxiliaryPanel
    }
}

/// CoreAudio process audio I/O state for a target PID (macOS 14.2+ public Process Object API).
public struct SkydiveAudioActivity: Sendable, Equatable {
    public let isRunningInput: Bool
    public let isRunningOutput: Bool

    public init(isRunningInput: Bool = false, isRunningOutput: Bool = false) {
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
    }
}

/// Raw multi-signal observation combined by `SkydiveStateFusion` to determine Skydive's lifecycle state.
public struct SkydiveSignalObservation: Sendable, Equatable {
    public let isInstalled: Bool
    public let runningPID: Int32?
    public let windows: SkydiveWindowLayerSnapshot
    public let audio: SkydiveAudioActivity
    /// True if SkydiveHelper (`com.openai.sky.dive.agent`) has active CoreAudio I/O.
    public let helperAudioActive: Bool
    /// True if read-only Accessibility inspection detects an active voice-session indicator
    /// (such as "Listening", "Speak to Skydive", "Starting voice", or "Cancel voice connection").
    public let hasVoiceActiveAXElement: Bool

    public init(
        isInstalled: Bool,
        runningPID: Int32?,
        windows: SkydiveWindowLayerSnapshot = SkydiveWindowLayerSnapshot(),
        audio: SkydiveAudioActivity = SkydiveAudioActivity(),
        helperAudioActive: Bool = false,
        hasVoiceActiveAXElement: Bool = false
    ) {
        self.isInstalled = isInstalled
        self.runningPID = runningPID
        self.windows = windows
        self.audio = audio
        self.helperAudioActive = helperAudioActive
        self.hasVoiceActiveAXElement = hasVoiceActiveAXElement
    }
}

/// Pure, deterministic state fusion rules combining install, process, CGWindow, CoreAudio, and AX signals.
public enum SkydiveStateFusion {
    public static let launcherWindowLayer = 104
    public static let workingOverlayLayers: Set<Int> = [102, 105, 106]
    public static let auxiliaryPanelLayers: Set<Int> = [3, 8, 101, 103]
    public static let statusBarWindowLayer = 25

    public static func resolve(_ observation: SkydiveSignalObservation) -> SkydiveState {
        if !observation.isInstalled && observation.runningPID == nil {
            return .notInstalled
        }
        guard observation.runningPID != nil else {
            return .notRunning
        }
        if observation.audio.isRunningInput
            || observation.audio.isRunningOutput
            || observation.helperAudioActive
            || observation.windows.hasOnscreenWorkingLayer
            || observation.hasVoiceActiveAXElement
        {
            return .working
        }
        if observation.windows.hasOnscreenLauncherLayer
            || observation.windows.hasOnscreenAuxiliaryPanel
        {
            return .visible
        }
        return .closed
    }

    /// Classifies a single onscreen CGWindow dictionary's layer, alpha, and geometry into window flags.
    static func classifyOnscreenWindow(
        layer: Int,
        alpha: Double,
        bounds: CGRect
    ) -> (isLauncher: Bool, isWorking: Bool, isAuxiliary: Bool) {
        guard alpha > 0.01 else {
            return (false, false, false)
        }
        guard bounds.width >= 16, bounds.height >= 16 else {
            return (false, false, false)
        }

        if layer == launcherWindowLayer {
            return (true, false, false)
        }
        if workingOverlayLayers.contains(layer) {
            return (false, true, false)
        }
        if auxiliaryPanelLayers.contains(layer) || layer > 106 {
            return (false, false, true)
        }
        // Layer 25 holds small menu bar NSStatusItem windows (~30x24 at top edge).
        // Only treat larger non-menubar panels at layer 25 as active Skydive UI.
        if layer == statusBarWindowLayer {
            let isMenuBarIcon = bounds.width <= 100 && bounds.height <= 44
            return (false, false, !isMenuBarIcon)
        }
        return (false, false, false)
    }
}
