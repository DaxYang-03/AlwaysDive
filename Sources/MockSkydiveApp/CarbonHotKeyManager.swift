import Carbon.HIToolbox
import Foundation

@MainActor
final class CarbonHotKeyManager {
    enum HotKeyAction: UInt32 {
        case toggleLauncher = 1
        case stopWorking = 2
    }

    private static let signature: OSType = 0x4D534B59 // "MSKY"

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var signalSource: DispatchSourceSignal?
    private let onAction: @MainActor (HotKeyAction) -> Void

    init(onAction: @escaping @MainActor (HotKeyAction) -> Void) {
        self.onAction = onAction
    }

    func install(wakeHotKey: MockHotKeySpec?, stopHotKey: MockHotKeySpec = .stopShortcut) {
        installCarbonHandler()
        if let wakeHotKey {
            register(spec: wakeHotKey, action: .toggleLauncher)
        }
        register(spec: stopHotKey, action: .stopWorking)
        installSIGUSR1Fallback()
    }

    func uninstall() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()

        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }

        signalSource?.cancel()
        signalSource = nil
    }

    private func installCarbonHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let userData = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, eventRef, userData in
            guard let eventRef, let userData else {
                return OSStatus(eventNotHandledErr)
            }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr, let action = HotKeyAction(rawValue: hotKeyID.id) else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<CarbonHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    manager.handleAction(action)
                }
            }
            return noErr
        }

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
        if status != noErr {
            fputs("MockSkydiveApp warning: InstallEventHandler failed with status \(status)\n", stderr)
        }
    }

    private func register(spec: MockHotKeySpec, action: HotKeyAction) {
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            spec.keyCode,
            spec.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs[action.rawValue] = ref
        } else {
            fputs(
                "MockSkydiveApp warning: could not register hotkey \(spec.displayLabel) (status \(status)); SIGUSR1 fallback remains active.\n",
                stderr
            )
        }
    }

    private func installSIGUSR1Fallback() {
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handleAction(.toggleLauncher)
            }
        }
        source.resume()
        signalSource = source
    }

    private func handleAction(_ action: HotKeyAction) {
        onAction(action)
    }
}
