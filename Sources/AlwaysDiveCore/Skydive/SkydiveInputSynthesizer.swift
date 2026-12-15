import CoreGraphics
import Foundation

/// Only configured global shortcuts go to the event tap. Command text is
/// restricted to a verified Skydive process, even during compatibility input.
enum SkydiveInputSynthesizer {
    static func postShortcut(_ shortcut: SkydiveWakeShortcut) async throws {
        try Task.checkCancellation()
        try await postKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers)
    }

    private static func postKey(keyCode: UInt16, modifiers: UInt64 = 0) async throws {
        try postKeyEvent(keyCode: keyCode, modifiers: modifiers, keyDown: true)
        defer { try? postKeyEvent(keyCode: keyCode, modifiers: modifiers, keyDown: false) }
        try await Task.sleep(nanoseconds: 12_000_000)
    }

    /// Splits a string's UTF-16 code units into chunks without ever bisecting a UTF-16 surrogate pair.
    static func utf16Chunks(for text: String, maxChunkUnits: Int = 16) -> [[UInt16]] {
        let utf16Units = Array(text.utf16)
        guard !utf16Units.isEmpty else { return [] }

        let limit = max(2, maxChunkUnits)
        var chunks: [[UInt16]] = []
        var offset = 0

        while offset < utf16Units.count {
            var end = min(offset + limit, utf16Units.count)
            if end < utf16Units.count, UTF16.isLeadSurrogate(utf16Units[end - 1]) {
                if end - offset > 1 {
                    end -= 1
                } else {
                    end += 1
                }
            }
            chunks.append(Array(utf16Units[offset..<end]))
            offset = end
        }

        return chunks
    }

    private static func postKeyEvent(keyCode: UInt16, modifiers: UInt64, keyDown: Bool) throws {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown)
        else {
            throw SkydiveBridgeError.injectionFailed("无法发送 Skydive 快捷键")
        }
        event.flags = CGEventFlags(rawValue: modifiers)
        event.post(tap: .cghidEventTap)
    }

    static func postUnicodeChunk(_ units: [UInt16], to pid: pid_t) throws {
        guard pid > 0, let source = CGEventSource(stateID: .privateState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        else {
            throw SkydiveBridgeError.injectionFailed("无法向 Skydive 定向输入")
        }

        var mutableUnits = units
        mutableUnits.withUnsafeMutableBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            keyDown.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: baseAddress)
            keyUp.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: baseAddress)
        }

        keyDown.flags = []
        keyUp.flags = []
        keyDown.postToPid(pid)
        keyUp.postToPid(pid)
    }
}
