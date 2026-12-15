import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Synchronization
import XCTest
@testable import AlwaysDiveCore

final class SkydiveBridgeTests: XCTestCase {
    // MARK: - Multi-Signal State Fusion

    func testStateFusionNotInstalledAndNotRunning() {
        let notInstalled = SkydiveSignalObservation(
            isInstalled: false,
            runningPID: nil
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(notInstalled), .notInstalled)

        let notRunning = SkydiveSignalObservation(
            isInstalled: true,
            runningPID: nil
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(notRunning), .notRunning)
    }

    func testStateFusionClosedVisibleAndWorkingWindows() {
        let closed = SkydiveSignalObservation(
            isInstalled: true,
            runningPID: 45898,
            windows: SkydiveWindowLayerSnapshot(
                hasOnscreenLauncherLayer: false,
                hasOnscreenWorkingLayer: false
            ),
            audio: SkydiveAudioActivity(isRunningInput: false, isRunningOutput: false)
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(closed), .closed)

        let visible = SkydiveSignalObservation(
            isInstalled: true,
            runningPID: 45898,
            windows: SkydiveWindowLayerSnapshot(
                hasOnscreenLauncherLayer: true,
                hasOnscreenWorkingLayer: false
            ),
            audio: SkydiveAudioActivity(isRunningInput: false, isRunningOutput: false)
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(visible), .visible)

        let auxiliaryVisible = SkydiveSignalObservation(
            isInstalled: true,
            runningPID: 45898,
            windows: SkydiveWindowLayerSnapshot(
                hasOnscreenLauncherLayer: false,
                hasOnscreenWorkingLayer: false,
                hasOnscreenAuxiliaryPanel: true
            ),
            audio: SkydiveAudioActivity()
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(auxiliaryVisible), .visible)

        let workingOverlay = SkydiveSignalObservation(
            isInstalled: true,
            runningPID: 45898,
            windows: SkydiveWindowLayerSnapshot(
                hasOnscreenLauncherLayer: false,
                hasOnscreenWorkingLayer: true
            ),
            audio: SkydiveAudioActivity(isRunningInput: false, isRunningOutput: false)
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(workingOverlay), .working)
    }

    func testStateFusionCoreAudioHelperAndAXVoiceSignalsOverrideVisibleOrHidden() {
        // Mirrors Skydive's "Keep sessions active when the composer is hidden" setting.
        let micActiveWhileHidden = SkydiveSignalObservation(
            isInstalled: true,
            runningPID: 45898,
            windows: SkydiveWindowLayerSnapshot(),
            audio: SkydiveAudioActivity(isRunningInput: true, isRunningOutput: false)
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(micActiveWhileHidden), .working)

        let outputActive = SkydiveSignalObservation(
            isInstalled: true,
            runningPID: 45898,
            windows: SkydiveWindowLayerSnapshot(hasOnscreenLauncherLayer: true),
            audio: SkydiveAudioActivity(isRunningInput: false, isRunningOutput: true)
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(outputActive), .working)

        let helperAudioActive = SkydiveSignalObservation(
            isInstalled: true,
            runningPID: 45898,
            windows: SkydiveWindowLayerSnapshot(),
            audio: SkydiveAudioActivity(),
            helperAudioActive: true
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(helperAudioActive), .working)

        // Covers WebRTC "Starting voice" / "Listening" ramp-up before CoreAudio flips isRunningInput.
        let voiceAXActive = SkydiveSignalObservation(
            isInstalled: true,
            runningPID: 45898,
            windows: SkydiveWindowLayerSnapshot(hasOnscreenLauncherLayer: true),
            audio: SkydiveAudioActivity(),
            hasVoiceActiveAXElement: true
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(voiceAXActive), .working)
    }

    func testStateFusionSupportsUnbundledRunningMockProcess() {
        let unbundledMock = SkydiveSignalObservation(
            isInstalled: false,
            runningPID: 12345,
            windows: SkydiveWindowLayerSnapshot(hasOnscreenLauncherLayer: true, hasOnscreenWorkingLayer: false),
            audio: SkydiveAudioActivity()
        )
        XCTAssertEqual(SkydiveStateFusion.resolve(unbundledMock), .visible)
    }

    func testWindowClassificationIgnoresTransparentTinyAndMenuBarWindows() {
        let transparent = SkydiveStateFusion.classifyOnscreenWindow(
            layer: 104,
            alpha: 0.0,
            bounds: CGRect(x: 0, y: 0, width: 500, height: 120)
        )
        XCTAssertFalse(transparent.isLauncher || transparent.isWorking || transparent.isAuxiliary)

        let tinyPlaceholder = SkydiveStateFusion.classifyOnscreenWindow(
            layer: 104,
            alpha: 1.0,
            bounds: CGRect(x: 0, y: 0, width: 4, height: 4)
        )
        XCTAssertFalse(tinyPlaceholder.isLauncher || tinyPlaceholder.isWorking || tinyPlaceholder.isAuxiliary)

        let menuBarIcon = SkydiveStateFusion.classifyOnscreenWindow(
            layer: 25,
            alpha: 1.0,
            bounds: CGRect(x: 900, y: 0, width: 32, height: 24)
        )
        XCTAssertFalse(menuBarIcon.isLauncher || menuBarIcon.isWorking || menuBarIcon.isAuxiliary)

        let largeStatusOverlay = SkydiveStateFusion.classifyOnscreenWindow(
            layer: 25,
            alpha: 1.0,
            bounds: CGRect(x: 400, y: 80, width: 420, height: 96)
        )
        XCTAssertTrue(largeStatusOverlay.isAuxiliary)

        let floatingPanel = SkydiveStateFusion.classifyOnscreenWindow(
            layer: 3,
            alpha: 1.0,
            bounds: CGRect(x: 500, y: 50, width: 320, height: 80)
        )
        XCTAssertTrue(floatingPanel.isAuxiliary)

        let normalSettingsWindow = SkydiveStateFusion.classifyOnscreenWindow(
            layer: 0,
            alpha: 1.0,
            bounds: CGRect(x: 200, y: 200, width: 540, height: 480)
        )
        XCTAssertFalse(normalSettingsWindow.isLauncher || normalSettingsWindow.isWorking || normalSettingsWindow.isAuxiliary)

        let launcherWindow = SkydiveStateFusion.classifyOnscreenWindow(
            layer: 104,
            alpha: 1.0,
            bounds: CGRect(x: 610, y: 5, width: 509, height: 116)
        )
        XCTAssertTrue(launcherWindow.isLauncher)

        let cursorOverlay = SkydiveStateFusion.classifyOnscreenWindow(
            layer: 105,
            alpha: 1.0,
            bounds: CGRect(x: 451, y: 726, width: 28, height: 40)
        )
        XCTAssertTrue(cursorOverlay.isWorking)
    }

    // MARK: - Accessibility Matchers & Geometry Guards

    func testAccessibilityUsableTextAreaSizeRejectsCollapsedEditors() {
        XCTAssertFalse(SkydiveAccessibilityHelper.isUsableTextAreaSize(.zero))
        XCTAssertFalse(SkydiveAccessibilityHelper.isUsableTextAreaSize(CGSize(width: 1, height: 1)))
        XCTAssertFalse(SkydiveAccessibilityHelper.isUsableTextAreaSize(CGSize(width: 400, height: 0)))
        XCTAssertFalse(SkydiveAccessibilityHelper.isUsableTextAreaSize(CGSize(width: 12, height: 24)))
        XCTAssertTrue(SkydiveAccessibilityHelper.isUsableTextAreaSize(CGSize(width: 360, height: 32)))
        XCTAssertTrue(SkydiveAccessibilityHelper.isUsableTextAreaSize(CGSize(width: 188, height: 20)))
    }

    func testAccessibilityButtonAndVoiceActiveMatchers() {
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesExpandVoiceButtonLabel("Expand voice input"))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesExpandVoiceButtonLabel("  expand voice input "))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesExpandVoiceButtonLabel("Hide Skydive"))

        XCTAssertTrue(SkydiveAccessibilityHelper.matchesSendButtonLabel("Send this request to Skydive"))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesSendButtonLabel("Cancel"))

        XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Listening"))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Listening..."))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Speak to Skydive"))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Starting voice"))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Cancel voice connection"))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Stop and hide composer"))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Unmute microphone"))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("I was listening to music"))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Ask anything"))
    }

    // MARK: - UTF-8 8192-Byte Safe Truncation

    func testUTF8SanitizerRejectsEmptyAndStripsNUL() {
        XCTAssertNil(UTF8CommandSanitizer.sanitize(""))
        XCTAssertNil(UTF8CommandSanitizer.sanitize("   \n\t  "))
        XCTAssertNil(UTF8CommandSanitizer.sanitize("\u{0000}   "))
        XCTAssertEqual(UTF8CommandSanitizer.sanitize("  打开\u{0000}Safari \n"), "打开Safari")
    }

    func testUTF8SanitizerPreservesMultiByteChineseCharacters() {
        // Each Chinese character is 3 bytes in UTF-8. 3000 chars = 9000 bytes (> 8192).
        let longChinese = String(repeating: "测", count: 3000)
        guard let sanitized = UTF8CommandSanitizer.sanitize(longChinese) else {
            return XCTFail("Expected non-nil sanitized Chinese string")
        }

        XCTAssertLessThanOrEqual(sanitized.utf8.count, 8192)
        // floor(8192 / 3) = 2730 characters = 8190 UTF-8 bytes without splitting any code point.
        XCTAssertEqual(sanitized.count, 2730)
        XCTAssertEqual(sanitized.utf8.count, 8190)
        XCTAssertEqual(sanitized, String(repeating: "测", count: 2730))
    }

    func testUTF8SanitizerPreservesEmojiGraphemeClusters() {
        // Family emoji is multi-scalar UTF-8 (> 4 bytes); small limit must not split the cluster.
        let family = "👨‍👩‍👧‍👦"
        let familyBytes = family.utf8.count
        let input = "ab" + family + "cd"

        let truncatedBeforeEmoji = UTF8CommandSanitizer.sanitize(input, maxBytes: 2 + familyBytes - 1)
        XCTAssertEqual(truncatedBeforeEmoji, "ab")

        let truncatedAfterEmoji = UTF8CommandSanitizer.sanitize(input, maxBytes: 2 + familyBytes)
        XCTAssertEqual(truncatedAfterEmoji, "ab" + family)
    }

    func testUnicodeFallbackUTF16ChunksNeverSplitSurrogatePairs() {
        // 15 BMP code units followed by a 2-unit surrogate pair emoji places the lead surrogate
        // directly at index 15 (the boundary of a 16-unit chunk).
        let text = "0123456789abcde😀中文🚀end"
        let chunks = SkydiveInputSynthesizer.utf16Chunks(for: text, maxChunkUnits: 16)

        XCTAssertGreaterThanOrEqual(chunks.count, 2)
        for chunk in chunks {
            XCTAssertFalse(chunk.isEmpty)
            if let last = chunk.last {
                XCTAssertFalse(UTF16.isLeadSurrogate(last), "Chunk ended with orphaned lead surrogate")
            }
            if let first = chunk.first {
                XCTAssertFalse(UTF16.isTrailSurrogate(first), "Chunk started with orphaned trail surrogate")
            }
            XCTAssertNotNil(String(utf16CodeUnits: chunk, count: chunk.count))
        }

        let reconstructed = chunks.map { String(utf16CodeUnits: $0, count: $0.count) }.joined()
        XCTAssertEqual(reconstructed, text)
    }

    // MARK: - Pasteboard Transaction (Isolated Named Pasteboard)

    @MainActor
    func testPasteboardTransactionLosslessCaptureWriteAndRestore() {
        let pb = NSPasteboard(name: NSPasteboard.Name("com.alwaysdive.tests.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        let customType = NSPasteboard.PasteboardType("com.alwaysdive.test.binary")
        let originalBinary = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x42])

        pb.clearContents()
        let seedItem = NSPasteboardItem()
        seedItem.setString("用户原有剪贴板文本", forType: .string)
        seedItem.setData(originalBinary, forType: customType)
        XCTAssertTrue(pb.writeObjects([seedItem]))

        let snapshot = PasteboardTransaction.capture(from: pb)
        XCTAssertEqual(snapshot.items.count, 1)

        let writeCount = PasteboardTransaction.writeTransientString("帮我打开日历", to: pb)
        XCTAssertEqual(pb.string(forType: .string), "帮我打开日历")
        XCTAssertNotNil(pb.data(forType: PasteboardTransaction.transientType))
        XCTAssertNotNil(pb.data(forType: PasteboardTransaction.autoGeneratedType))

        let restored = PasteboardTransaction.restore(snapshot, expectedChangeCount: writeCount, to: pb)
        XCTAssertTrue(restored)
        XCTAssertEqual(pb.string(forType: .string), "用户原有剪贴板文本")
        XCTAssertEqual(pb.data(forType: customType), originalBinary)
        XCTAssertNil(pb.data(forType: PasteboardTransaction.transientType))
    }

    @MainActor
    func testPasteboardTransactionSkipsRestoreWhenModifiedExternally() {
        let pb = NSPasteboard(name: NSPasteboard.Name("com.alwaysdive.tests.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        pb.clearContents()
        pb.setString("before", forType: .string)
        let snapshot = PasteboardTransaction.capture(from: pb)

        let writeCount = PasteboardTransaction.writeTransientString("injected", to: pb)

        // Simulate user copying something new before restore runs.
        pb.clearContents()
        pb.setString("user-new-copy", forType: .string)

        let restored = PasteboardTransaction.restore(snapshot, expectedChangeCount: writeCount, to: pb)
        XCTAssertFalse(restored)
        XCTAssertEqual(pb.string(forType: .string), "user-new-copy")
    }

    // MARK: - Shortcut Encoding, Diagnostics & Factory

    func testShortcutDefaultsAndCodableRoundTrip() throws {
        XCTAssertEqual(SkydiveWakeShortcut.defaultControlSpace.keyCode, 49)
        XCTAssertEqual(SkydiveWakeShortcut.defaultControlSpace.modifiers, SkydiveModifierFlags.control)

        XCTAssertEqual(SkydiveWakeShortcut.switchToTextCommandD.keyCode, 2)
        XCTAssertEqual(SkydiveWakeShortcut.switchToTextCommandD.modifiers, SkydiveModifierFlags.command)

        XCTAssertEqual(SkydiveWakeShortcut.stopCommandShiftPeriod.keyCode, 47)
        XCTAssertEqual(
            SkydiveWakeShortcut.stopCommandShiftPeriod.modifiers,
            SkydiveModifierFlags.command | SkydiveModifierFlags.shift
        )

        let config = SkydiveBridgeConfig(targetMode: .mock, wakeShortcut: .defaultControlSpace)
        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(SkydiveBridgeConfig.self, from: encoded)
        XCTAssertEqual(decoded, config)
        XCTAssertEqual(decoded.bundleIdentifier, "com.alwaysdive.mockskydive")
    }

    func testFactoryBuildsRealAndMockBridges() async {
        let factory = SkydiveBridgeFactory()
        let realBridge = factory.makeBridge(config: SkydiveBridgeConfig(targetMode: .real))
        let mockBridge = factory.makeBridge(config: SkydiveBridgeConfig(targetMode: .mock))

        let realDiag = await realBridge.diagnostics()
        let mockDiag = await mockBridge.diagnostics()

        XCTAssertEqual(realDiag.bundleIdentifier, "com.openai.sky.dive")
        XCTAssertEqual(mockDiag.bundleIdentifier, "com.alwaysdive.mockskydive")
    }
}

// MARK: - Clipboard-free editor delivery

private final class TestCommandEditor: SkydiveCommandEditor {
    var claimWrite: (() throws -> Void)?
    var claimsWriteAtSetter: Bool { claimWrite != nil }
    var readRejection = SkydiveSubmissionBlock.unreadableText
    private var storedText: String? = ""
    var observePinnedText = false
    var observationCount = 0
    var observedValue: String? {
        observationCount += 1
        return observePinnedText ? storedText : value
    }
    var unreadablePollsAfterWrite = 0
    var value: String? {
        get {
            if !writes.isEmpty { postWriteReads += 1 }
            if hideOnFocusLoss && !hasReturnFocus { return nil }
            if !writes.isEmpty, unreadablePollsAfterWrite > 0 {
                unreadablePollsAfterWrite -= 1
                return nil
            }
            return storedText
        }
        set { storedText = newValue }
    }
    var supportedMethod: SkydiveDeliveryMethod = .axSelectedText
    var writes: [SkydiveDeliveryMethod] = []
    var afterWrite: (String) -> String? = { $0 }
    var sendEnabled = true
    var firstButtonRejection: SkydiveSubmissionBlock?
    var onReturnInspection: ((SkydiveReturnState) -> SkydiveSubmissionBlock?)?
    var accepted = true
    var consumed = true
    var pendingButtonPolls = 0
    var pendingConsumptionPolls = 0
    var attempts = 0
    var invalidatedBeforePress = false
    var hasVoiceControls = false
    var returns = 0
    var lostFocusAtRead: Int?
    var finalFocusBlock: SkydiveSubmissionBlock?
    var hideOnFocusLoss = false
    private var postWriteReads = 0
    var hasReturnFocus: Bool { lostFocusAtRead != postWriteReads }
    var returnFocusBlock: SkydiveSubmissionBlock? { hasReturnFocus ? nil : .lostFocus }

    var didConsumeText: Bool {
        if pendingConsumptionPolls > 0 {
            pendingConsumptionPolls -= 1
            return false
        }
        return consumed
    }

    func write(_ text: String, via method: SkydiveDeliveryMethod, beforeSetting: () throws -> Void) async throws -> Bool {
        if method == supportedMethod {
            try beforeSetting()
            try claimWrite?()
        }
        writes.append(method)
        guard method == supportedMethod else { return false }
        value = afterWrite(text)
        return true
    }

    func sendAction(returnState: SkydiveReturnState) -> Result<SkydiveSubmitAction, SkydiveSubmissionBlock> {
        if let issue = onReturnInspection?(returnState) { return .failure(issue) }
        if let firstButtonRejection {
            self.firstButtonRejection = nil
            return .failure(firstButtonRejection)
        }
        if pendingButtonPolls > 0 {
            pendingButtonPolls -= 1
            return .failure(.sendMissing)
        }
        let useReturn = !sendEnabled && returnState == .ready && hasVoiceControls
        guard sendEnabled || useReturn else { return .failure(.sendMissing) }
        return .success { expected, recheck in
            if useReturn {
                try recheck()
                if let reason = self.finalFocusBlock ?? self.returnFocusBlock { throw reason }
            }
            if self.invalidatedBeforePress || self.value?.utf8.elementsEqual(expected.utf8) != true {
                throw SkydiveBridgeError.injectionFailed("发送按钮失效，未发送")
            }
            try SkydiveReceiptObservation.current?.beginSubmission()
            self.attempts += 1
            if useReturn { self.returns += 1 }
            return self.accepted ? (useReturn ? .targetedReturn : .axPress) : nil
        }
    }
}

extension SkydiveBridgeTests {
    func testDeliveryOnlyFallsBackWhenWritingIsUnsupported() async throws {
        let text = "第一行\nSecond line 👩‍💻 e\u{301}"
        let methods: [SkydiveDeliveryMethod] = [.axSelectedText, .axValue, .targetedUnicode]
        for (index, method) in methods.enumerated() {
            let editor = TestCommandEditor()
            editor.supportedMethod = method
            let result = try await SkydiveCommandDelivery.send(text, to: editor, timeout: .zero) {}
            XCTAssertTrue(result.confirmed)
            XCTAssertEqual(result.method, method)
            XCTAssertEqual(editor.writes, Array(methods.prefix(index + 1)))
            XCTAssertEqual(editor.value?.utf8.elementsEqual(text.utf8), true)
            XCTAssertEqual(editor.attempts, 1)
        }
    }

    func testDeliveryPreservesDraftIncludingWhitespaceAndUnreadableContent() async {
        for draft: String? in ["原有草稿", "  \n", "指令", nil] {
            let editor = TestCommandEditor()
            editor.value = draft
            await assertRefusesDelivery("指令", editor: editor)
            XCTAssertEqual(editor.value, draft)
            XCTAssertTrue(editor.writes.isEmpty)
        }
    }

    func testUnreadableDraftAndUnsupportedWritesAreDistinctAndNeverSent() async throws {
        let editor = TestCommandEditor()
        editor.value = nil
        do {
            _ = try await SkydiveCommandDelivery.send("测试", to: editor, timeout: .zero) {}
            XCTFail("An unavailable AXValue must not be treated as an empty draft")
        } catch let error as SkydiveBridgeError {
            XCTAssertEqual(error, .editorUnreadable)
        }
        XCTAssertTrue(editor.writes.isEmpty)
        editor.value = ""
        editor.supportedMethod = .targetedUnicode
        do {
            _ = try await SkydiveCommandDelivery.send("测试", to: editor, timeout: .zero, directOnly: true) {}
            XCTFail("A direct-only operation must not fall back to typing")
        } catch let error as SkydiveBridgeError {
            XCTAssertEqual(error, .editorNotWritable)
        }
        XCTAssertEqual(editor.writes, [.axSelectedText, .axValue])
        XCTAssertEqual(editor.attempts, 0)
    }

    func testDeliveryRejectsPrefixSuffixPartialAndUnverifiedWritesWithoutRetry() async {
        let command = "1234567890abcdef 保存文件，先不要发送"
        for actual: String? in ["1234567890abcdef", "草稿" + command, command + "\n", "", nil] {
            let editor = TestCommandEditor()
            editor.afterWrite = { _ in actual }
            await assertRefusesDelivery(command, editor: editor)
            XCTAssertEqual(editor.writes, [.axSelectedText])
        }
    }

    func testDeliveryRequiresEntireCommandInEditorAtSubmitTime() async {
        let editor = TestCommandEditor()
        await assertRefusesDelivery("当日安排", editor: editor) {
            if !editor.writes.isEmpty { editor.value = "当日安排（用户又改动了）" }
        }
        XCTAssertEqual(editor.writes, [.axSelectedText])
    }

    func testDeliveryStopsWhenMicBecomesBusyBeforeSubmission() async {
        let editor = TestCommandEditor()
        await assertRefusesDelivery("准备材料", editor: editor) {
            if !editor.writes.isEmpty {
                throw SkydiveBridgeError.injectionFailed("麦克风占用")
            }
        }
        XCTAssertEqual(editor.writes, [.axSelectedText])
    }

    func testCancelledDeliveryCannotPressSendAfterWriting() async {
        let test = Task {
            let editor = TestCommandEditor()
            do {
                _ = try await SkydiveCommandDelivery.send("撤销", to: editor) {
                    if !editor.writes.isEmpty { withUnsafeCurrentTask { $0?.cancel() } }
                }
                return false
            } catch is CancellationError {
                return editor.writes == [.axSelectedText] && editor.attempts == 0
            } catch {
                return false
            }
        }
        let cancelledCleanly = await test.value
        XCTAssertTrue(cancelledCleanly)
    }

    func testDeliveryNeverSubmitsWithoutEnabledSendButton() async {
        let editor = TestCommandEditor()
        editor.sendEnabled = false
        await assertRefusesDelivery("等待绑定更新", editor: editor)
        XCTAssertEqual(editor.writes, [.axSelectedText])
    }

    func testInvalidatedButtonFailsBeforePressWithoutUnconfirmedReceiptOrRetry() async {
        let editor = TestCommandEditor()
        editor.invalidatedBeforePress = true
        await assertRefusesDelivery("撤回前避免重复", editor: editor)
        XCTAssertEqual(editor.writes, [.axSelectedText])
        XCTAssertEqual(editor.attempts, 0)
    }

    func testSubmissionUncertainNeverPressesTwiceOrClaimsSuccess() async throws {
        for accepted in [false, true] {
            let editor = TestCommandEditor()
            editor.accepted = accepted
            editor.consumed = false
            let result = try await SkydiveCommandDelivery.send("第一条指令", to: editor, timeout: .zero) {}
            XCTAssertFalse(result.confirmed)
            XCTAssertEqual(editor.attempts, 1)
            XCTAssertEqual(editor.writes, [.axSelectedText])
        }
    }

    func testDisappearingButtonMayReturnAXFailureAndStillConsumeCommand() async throws {
        for status: AXError in [.failure, .cannotComplete, .invalidUIElement] {
            for consumed in [true, false] {
                let editor = TestCommandEditor()
                editor.accepted = SkydiveAccessibilityHelper.mayHavePerformedPress(status)
                editor.consumed = consumed
                let result = try await SkydiveCommandDelivery.send("切换输入框", to: editor, timeout: .zero) {}
                XCTAssertEqual(result.confirmed, consumed)
                XCTAssertEqual(editor.attempts, 1)
            }
        }
        XCTAssertFalse(SkydiveAccessibilityHelper.mayHavePerformedPress(.actionUnsupported))
    }

    func testDeliveryWaitsForDelayedButtonAndConfirmationWithoutRepeatingPress() async throws {
        let editor = TestCommandEditor()
        editor.accepted = SkydiveAccessibilityHelper.mayHavePerformedPress(.failure)
        editor.pendingButtonPolls = 1
        editor.pendingConsumptionPolls = 2
        let result = try await SkydiveCommandDelivery.send("延迟响应", to: editor) {}
        XCTAssertTrue(result.confirmed)
        XCTAssertEqual(editor.writes, [.axSelectedText])
        XCTAssertEqual(editor.attempts, 1)
    }

    func testDeliveryWaitsForPinnedEditorToReappearDuringPanelResize() async throws {
        let editor = TestCommandEditor()
        editor.unreadablePollsAfterWrite = 2
        editor.pendingButtonPolls = 1
        let result = try await SkydiveCommandDelivery.send("展开面板", to: editor) {}
        XCTAssertTrue(result.confirmed)
        XCTAssertEqual(editor.writes, [.axSelectedText])
        XCTAssertEqual(editor.attempts, 1)
    }

    func testCompleteCommandEnforcesByteLimitWithoutSubmittingAPrefix() throws {
        let boundary = String(repeating: "测", count: 2730) + "12"
        XCTAssertEqual(boundary.utf8.count, 8192)
        XCTAssertEqual(try UTF8CommandSanitizer.completeCommand(" \(boundary)\n", maxBytes: 8192), boundary)
        XCTAssertThrowsError(try UTF8CommandSanitizer.completeCommand(boundary + "3", maxBytes: 10000))
        XCTAssertThrowsError(try UTF8CommandSanitizer.completeCommand("保存", maxBytes: 5))
        XCTAssertThrowsError(try UTF8CommandSanitizer.completeCommand(" \n ", maxBytes: 8192))
    }

    func testRealComposerTargetAndControlMatching() {
        let frame = CGRect(x: 600, y: 0, width: 500, height: 116)
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesLauncherFrame(frame.offsetBy(dx: 1, dy: 2), candidates: [frame]))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesLauncherFrame(frame.offsetBy(dx: 4, dy: -4), candidates: [frame]))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesLauncherFrame(frame.offsetBy(dx: 5, dy: 0), candidates: [frame]))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesLauncherFrame(frame.insetBy(dx: 2, dy: 2), candidates: [frame]))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesLauncherFrame(frame.insetBy(dx: 0, dy: 2.5), candidates: [frame]))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesLauncherFrame(frame.offsetBy(dx: 20, dy: 0), candidates: [frame]))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesLauncherFrame(frame, candidates: []))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesSendButtonLabel("Unmute microphone"))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesSendButtonLabel("Expand voice input"))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesSendButtonLabel("Do not send this request to Skydive"))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesSendButtonLabel("向 Skydive 发送此请求"))
        let diagnostics = SkydiveDiagnostics(
            isInstalled: true, launcherInputSetting: "voiceWithEditor",
            accessibilityGranted: true, microphoneGranted: true
        )
        XCTAssertTrue(diagnostics.recommendsTextModeSwitch)
    }

    func testDeliveryMethodKeepsOldResultDecodable() throws {
        let result = SkydiveInjectionResult(succeeded: true, latencyMs: 10)
        let data = try JSONEncoder().encode(result)
        XCTAssertNil(try JSONDecoder().decode(SkydiveInjectionResult.self, from: data).deliveryMethod)
        let direct = SkydiveInjectionResult(succeeded: true, latencyMs: 10, deliveryMethod: .axSelectedText)
        let encoded = try JSONEncoder().encode(direct)
        XCTAssertEqual(try JSONDecoder().decode(SkydiveInjectionResult.self, from: encoded), direct)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("submissionMethod"))
        XCTAssertNil(try JSONDecoder().decode(SkydiveInjectionResult.self, from: encoded).submissionMethod)
        for method: SkydiveSubmissionMethod in [.axPress, .targetedReturn] {
            let receipt = SkydiveInjectionResult(
                succeeded: true, latencyMs: 10, deliveryMethod: .axSelectedText, submissionMethod: method
            )
            let decoded = try JSONDecoder().decode(
                SkydiveInjectionResult.self, from: JSONEncoder().encode(receipt)
            )
            XCTAssertEqual(decoded.submissionMethod, method)
        }
    }

    func testFocusedReturnRecognizesOnlyVerifiedPairOfControls() {
        let controls = ["Mute microphone", "Stop Skydive"]
        XCTAssertTrue(SkydiveFocusedReturn.isComposer(buttons: controls, editorCount: 1))
        XCTAssertTrue(SkydiveFocusedReturn.isComposer(buttons: ["STOP SKYDIVE", "Mute Microphone"], editorCount: 1))
        for buttons in [
            controls + ["Send"], controls + ["Continue"], ["Mute microphone"], ["Stop Skydive", "Stop Skydive"],
            ["Unmute microphone", "Stop Skydive"], ["Mute microphone", "Stop Skydive later"]
        ] {
            XCTAssertFalse(SkydiveFocusedReturn.isComposer(buttons: buttons, editorCount: 1))
        }
        XCTAssertFalse(SkydiveFocusedReturn.isComposer(buttons: controls, editorCount: 2))
    }

    func testFocusedReturnRecognizesTextComposerWithoutPressingSpeakOrUnmute() {
        let stop = "Stop Skydive"
        for speak in ["Speak to Skydive", "与 Skydive 交谈", "与 Skydive 对话"] {
            XCTAssertTrue(SkydiveFocusedReturn.isComposer(buttons: [stop, speak], editorCount: 1))
            XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel(speak))
            XCTAssertFalse(SkydiveFocusedReturn.isComposer(buttons: [speak, stop, "Mute microphone"], editorCount: 1))
            XCTAssertFalse(SkydiveFocusedReturn.isComposer(buttons: [speak, stop], editorCount: 2))
            let labels: [String: AnyObject] = [kAXDescriptionAttribute: speak as NSString, kAXHelpAttribute: speak as NSString]
            XCTAssertEqual(SkydiveFocusedReturn.voiceButtonName(labels), "speak to skydive")
            for key in [kAXHelpAttribute, kAXTitleAttribute, "AXLabel"] {
                for conflict in ["Send", "Stop Skydive", "Unmute microphone", "Mute microphone", "Continue"] {
                    var conflicting = labels
                    conflicting[key] = conflict as NSString
                    XCTAssertNil(SkydiveFocusedReturn.voiceButtonName(conflicting))
                }
            }
        }
        for unknown in ["Unmute microphone", "Speak", "Speak to Skydive later", "Continue"] {
            XCTAssertFalse(SkydiveFocusedReturn.isComposer(buttons: [unknown, stop], editorCount: 1))
        }
    }

    func testFocusedReturnNeedsFinalPreflightEvenAfterStablePinnedText() async throws {
        let editor = TestCommandEditor()
        editor.observePinnedText = true
        editor.hasVoiceControls = true
        editor.sendEnabled = false
        // A sibling can change after a successful read-back. The action
        // must still preflight the complete transaction before pressing.
        editor.unreadablePollsAfterWrite = 1
        do {
            _ = try await SkydiveCommandDelivery.send("结果 A1", to: editor, allowFocusedReturn: true) {}
            XCTFail("A stable sample alone does not authorize a keypress")
        } catch let error as SkydiveBridgeError {
            XCTAssertEqual(error, .injectionFailed("发送按钮失效，未发送"))
        }
        XCTAssertGreaterThanOrEqual(editor.observationCount, 3)
        XCTAssertEqual(editor.writes, [.axSelectedText])
        XCTAssertEqual(editor.attempts, 0)
        XCTAssertEqual(editor.value, "结果 A1")
    }

    func testFocusedReturnDeniesBatchedControlsWithoutAPrimaryIdentity() {
        let speak = "Speak to Skydive" as NSString
        XCTAssertNil(SkydiveFocusedReturn.voiceButtonName([:]))
        XCTAssertNil(SkydiveFocusedReturn.voiceButtonName([kAXHelpAttribute: speak]))
        XCTAssertNil(SkydiveFocusedReturn.voiceButtonName([
            kAXDescriptionAttribute: NSNull(), kAXHelpAttribute: speak, kAXTitleAttribute: "" as NSString
        ]))
        XCTAssertNil(SkydiveFocusedReturn.voiceButtonName([
            kAXDescriptionAttribute: "Stop Skydive" as NSString, kAXHelpAttribute: speak
        ]))
        XCTAssertEqual(SkydiveFocusedReturn.voiceButtonName([kAXDescriptionAttribute: speak]), "speak to skydive")
    }

    func testFocusedReturnBlocksAChangeBetweenSamplingAndTheFinalFocusCheck() async throws {
        for reason: SkydiveSubmissionBlock in [.lostFocus, .wrongFocusedWindow, .inaccessibleFocus] {
            let editor = TestCommandEditor()
            editor.observePinnedText = true
            editor.hasVoiceControls = true
            editor.sendEnabled = false
            var checks = 0
            do {
                _ = try await SkydiveCommandDelivery.send("不可改写", to: editor, allowFocusedReturn: true) {
                    if !editor.writes.isEmpty {
                        checks += 1
                        if checks == 2 { editor.finalFocusBlock = reason }
                    }
                }
                XCTFail("The final pinned focus check must veto the event")
            } catch let error as SkydiveBridgeError {
                XCTAssertEqual(error, .injectionFailed("已写入，\(reason.detail)，未发送"))
            }
            XCTAssertEqual(checks, 2)
            XCTAssertEqual(editor.attempts, 0)
            XCTAssertEqual(editor.writes, [.axSelectedText])
            XCTAssertEqual(editor.value, "不可改写")
        }
    }

    func testFocusedReturnUsesTheSameVoiceLabelsForSessionProtectionAndSubmission() {
        for mute in ["Mute microphone", "将麦克风静音", "静音麦克风", "麦克风静音"] {
            for stop in ["Stop Skydive", "停止 Skydive", "停止Skydive"] {
                XCTAssertTrue(SkydiveFocusedReturn.isComposer(buttons: [mute, stop], editorCount: 1))
                XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel(mute))
                XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel(stop))
            }
        }
    }

    func testFocusedReturnCannotUseAConflictingSendLabel() {
        let send = "Send this request to Skydive"
        let valid = SkydiveAccessibilityHelper.hasOnlySendLabels
        XCTAssertTrue(valid([send, "Send", ""]))
        XCTAssertTrue(valid(["向 Skydive 发送此请求", "发送"]))
        XCTAssertFalse(valid(["Send"]))
        for other in ["Mute microphone", "停止 Skydive", "Expand voice input", "Delete"] {
            XCTAssertFalse(valid([send, other]))
            XCTAssertFalse(valid([other, send]))
        }
    }

    func testFocusedReturnRecognizesOnlyTheSlowConnectionNotice() {
        let match = SkydiveFocusedReturn.matchesSlowNotice(description:help:otherLabels:)
        let known = "Dismiss Slow connection"
        for label in [known, "DISMISS SLOW CONNECTION", "关闭连接缓慢提示", "关闭网络连接缓慢提示"] {
            XCTAssertTrue(match(label, label, [""]))
        }
        for unsafe in [
            "Dismiss", "Dismiss Disconnected", "Dismiss Slow connection and retry", "Retry", "停止 Skydive",
            "Send this request to Skydive", "网络已断开", "重新连接", "关闭提示", "Mute microphone"
        ] {
            XCTAssertFalse(match(unsafe, known, []))
            XCTAssertFalse(match(known, unsafe, []))
            XCTAssertFalse(match(known, known, [unsafe]))
        }
        XCTAssertFalse(match(known, nil, []))
        XCTAssertFalse(match(nil, known, []))
    }

    func testVoiceUsageNoticeRequiresBothExactAccessibilityLabels() {
        let match = SkydiveFocusedReturn.matchesUsageNotice(description:help:otherLabels:)
        let notice = "Dismiss usage notice"
        XCTAssertTrue(match(notice, notice, []))
        XCTAssertTrue(match(notice, notice, [""]))
        XCTAssertFalse(match(notice, nil, []))
        XCTAssertFalse(match(nil, notice, []))
        for text in [
            "Dismiss", "Dismiss Slow connection", "Dismiss usage notice and continue",
            "Continue", "Resume", "Retry", "Approve", "Confirm", "Mute microphone", "同意"
        ] {
            XCTAssertFalse(match(notice, text, []))
            XCTAssertFalse(match(text, notice, []))
            XCTAssertFalse(match(notice, notice, [text]))
            XCTAssertFalse(match(text, text, []))
        }
        XCTAssertNil(SkydiveAccessibilityHelper.voiceControl(notice))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesSendButtonLabel(notice))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesExpandVoiceButtonLabel(notice))
    }

    func testUsageReminderDoesNotAuthorizeAnotherAction() {
        let classify = SkydiveFocusedReturn.hasConflictingLabels
        let notice = "Dismiss usage notice" as NSString
        XCTAssertFalse(classify([kAXDescriptionAttribute: notice, kAXHelpAttribute: notice]))
        XCTAssertTrue(classify([kAXDescriptionAttribute: notice, kAXHelpAttribute: "Retry" as NSString]))
        XCTAssertTrue(classify([kAXDescriptionAttribute: notice, kAXTitleAttribute: "Continue" as NSString]))
        XCTAssertTrue(classify([kAXDescriptionAttribute: "Mute microphone" as NSString, "AXLabel": notice]))
        XCTAssertFalse(classify([kAXDescriptionAttribute: "Unknown action" as NSString]))
        XCTAssertFalse(SkydiveFocusedReturn.isComposer(
            buttons: ["Mute microphone", "Stop Skydive", notice as String], editorCount: 1
        ))
    }

    func testVoiceInspectionReportsTheExactRejectionBeforeAnyWrite() {
        let reports = Mutex<[(SkydiveDeliveryStage, SkydiveSubmissionBlock?)]>([])
        let observe: RealSkydiveBridge.DeliveryObserver = { stage, snapshot in
            reports.withLock { $0.append((stage, snapshot?.submissionBlock)) }
        }
        let failures: [SkydiveSubmissionBlock] = [.unknownButton, .unknownAction, .conflictingLabels]
        for block in failures {
            XCTAssertThrowsError(try SkydiveVoiceTransition.reject(block, observer: observe))
        }
        XCTAssertNoThrow(try SkydiveVoiceTransition.reject(.incompleteTree, observer: observe))
        let frames = reports.withLock { $0 }
        XCTAssertEqual(frames.compactMap { $0.1 }, failures)
        XCTAssertEqual(frames.map { $0.0 }, Array(repeating: .inspectingEditor, count: failures.count))
    }

    func testFocusedReturnWaitsForLateControlsAndPreservesChineseEnglishAndAlphanumericBytes() async throws {
        for (index, text) in ["只回复确认", "Reply OK only", "ABCxYz3758"].enumerated() {
            let editor = TestCommandEditor()
            editor.sendEnabled = false
            editor.hasVoiceControls = true
            // 40 polls at 20 ms exceeds the old 750 ms budget.
            editor.pendingButtonPolls = index == 0 ? 40 : 0
            let receipt = try await SkydiveCommandDelivery.send(
                text, to: editor, directOnly: true, allowFocusedReturn: true
            ) {}
            XCTAssertTrue(receipt.confirmed)
            XCTAssertEqual(receipt.submissionMethod, .targetedReturn)
            XCTAssertEqual(editor.writes, [.axSelectedText])
            XCTAssertEqual(editor.value?.utf8.elementsEqual(text.utf8), true)
            XCTAssertEqual(editor.attempts, 1)
            XCTAssertEqual(editor.returns, 1)
        }
    }

    func testFocusedReturnYieldsToAUniqueButtonThatAppearsAfterTheEditorSettles() async throws {
        let editor = TestCommandEditor()
        editor.hasVoiceControls = true
        editor.pendingButtonPolls = 9
        let receipt = try await SkydiveCommandDelivery.send(
            "verify A1 原文", to: editor, allowFocusedReturn: true
        ) {}
        XCTAssertEqual(receipt.submissionMethod, .axPress)
        XCTAssertEqual(editor.writes, [.axSelectedText])
        XCTAssertEqual(editor.attempts, 1)
        XCTAssertEqual(editor.returns, 0)
    }

    func testFocusedReturnRestartsTheStabilityIntervalAfterAnUnreadableSample() {
        var gate = SkydiveReturnReadiness()
        XCTAssertEqual(gate.observe(nil, exact: true, elapsed: .zero), .unstableText)
        XCTAssertEqual(gate.observe(.inaccessibleFocus, exact: true, elapsed: .milliseconds(70)), .inaccessibleFocus)
        XCTAssertEqual(gate.observe(nil, exact: true, elapsed: .milliseconds(180)), .unstableText)
        XCTAssertEqual(gate.observe(nil, exact: false, elapsed: .milliseconds(280)), .unreadableText)
        XCTAssertEqual(gate.observe(nil, exact: true, elapsed: .milliseconds(300)), .unstableText)
        XCTAssertEqual(gate.observe(nil, exact: true, elapsed: .milliseconds(419)), .unstableText)
        XCTAssertNil(gate.observe(nil, exact: true, elapsed: .milliseconds(420)))
    }

    func testFocusedReturnRejectsAnExplicitChangeEvenOnTheFirstPostWriteObservation() {
        for reason: SkydiveSubmissionBlock in [
            .lostFocus, .wrongFocusedWindow, .wrongFocusedEditor, .wrongOwner, .wrongAncestor, .targetChanged
        ] {
            var gate = SkydiveReturnReadiness()
            XCTAssertEqual(gate.observe(reason, exact: false, elapsed: .zero), reason)
            XCTAssertEqual(gate.observe(nil, exact: true, elapsed: .milliseconds(200)), reason)
            XCTAssertEqual(gate.observe(nil, exact: true, elapsed: .milliseconds(500)), reason)
        }
    }

    func testFocusedReturnRefusesTransientConflictsAndReportsOnlyAnonymousReasons() async throws {
        let text = "private-command-123"
        for reason: SkydiveSubmissionBlock in [
            .activeSession, .targetOutput, .multipleEditors, .windowHidden, .targetChanged, .sendAmbiguous, .conflictingLabels
        ] {
            let editor = TestCommandEditor()
            if reason == .sendAmbiguous || reason == .conflictingLabels {
                editor.firstButtonRejection = reason
            } else {
                editor.unreadablePollsAfterWrite = 1
                editor.readRejection = reason
            }
            let reports = Mutex<[(SkydiveDeliveryStage, SkydiveEditorDiagnostics?)]>([])
            do {
                _ = try await SkydiveCommandDelivery.send(
                    text, to: editor, allowFocusedReturn: true,
                    observer: { stage, report in reports.withLock { $0.append((stage, report)) } }
                ) {}
                XCTFail("The next poll must not be allowed to submit")
            } catch let error as SkydiveBridgeError {
                XCTAssertEqual(error, .injectionFailed("已写入，\(reason.detail)，未发送"))
            }
            let events = reports.withLock { $0 }
            XCTAssertEqual(events.map(\.0), [.checkingWrite, .written, .submissionRejected])
            let report = try XCTUnwrap(events.last?.1)
            XCTAssertEqual(report.submissionBlock, reason)
            XCTAssertNil(report.submissionMethod)
            let json = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
            XCTAssertFalse(json.contains(text))
            XCTAssertTrue(json.contains(reason.rawValue))
            XCTAssertEqual(editor.attempts, 0)
            XCTAssertEqual(editor.writes, [.axSelectedText])
            XCTAssertEqual(editor.value, text)
        }
    }

    func testFocusedReturnRequiresProvenFreshAndUniqueColdLaunch() {
        let request = Date(timeIntervalSince1970: 100)
        let started = request.addingTimeInterval(0.1)
        let verify = RealSkydiveBridge.isFreshLaunch(pid:started:requested:running:)
        XCTAssertTrue(verify(123, started, request, [123]))
        XCTAssertFalse(verify(123, request.addingTimeInterval(-0.1), request, [123]))
        XCTAssertFalse(verify(123, nil, request, [123]))
        XCTAssertFalse(verify(123, started, request, []))
        XCTAssertFalse(verify(123, started, request, [123, 456]))
        XCTAssertFalse(verify(123, started, request, [456]))
        XCTAssertFalse(verify(0, started, request, [0]))
    }

    func testFocusedReturnMatchesUniqueLauncherWindowsIndependentlyOfTheirCount() {
        let panels = (0..<4).map { CGRect(x: $0 * 100 - 200, y: 5, width: 200, height: 120) }
        let verify = SkydiveAccessibilityHelper.hasUniqueLauncherWindows(cg:ax:)
        XCTAssertTrue(verify(panels, Array(panels.reversed())))
        XCTAssertFalse(verify(panels, Array(panels.dropLast())))
        XCTAssertFalse(verify(panels, panels + [panels[0]]))
        XCTAssertFalse(verify(panels, Array(panels.dropLast()) + [panels[0]]))
        XCTAssertFalse(verify([], []))
    }

    func testFocusedReturnIgnoresPassiveDecorationsButRejectsInteractiveControls() {
        for role in ["AXImage", "AXStaticText", "AXUnknown", "AXGroup"] {
            XCTAssertTrue(SkydiveFocusedReturn.passive(
                role: role, actions: [], main: false, expanding: false, leaf: true
            ))
            for action in ["AXPress", "AXConfirm", "AXCancel", "AXCustomAction"] {
                XCTAssertFalse(SkydiveFocusedReturn.passive(
                    role: role, actions: [action], main: false, expanding: false, leaf: true
                ))
            }
        }
    }

    func testFocusedReturnAllowsPageScrollingOnlyOnThePinnedEditorsOwnScrollArea() {
        let directions = ["AXScrollLeftByPage", "AXScrollRightByPage", "AXScrollUpByPage", "AXScrollDownByPage"]
        func permits(_ actions: [String], role: String = "AXScrollArea", main: Bool = true, owns: Bool = true) -> Bool {
            SkydiveFocusedReturn.passive(
                role: role, actions: actions, main: main, expanding: false, leaf: false, ownsEditor: owns
            )
        }
        XCTAssertTrue(permits(directions))
        XCTAssertTrue(permits(directions + ["AXShowMenu", "AXScrollToVisible"]))
        for action in directions {
            XCTAssertTrue(permits([action]))
            XCTAssertFalse(permits([action], main: false))
            XCTAssertFalse(permits([action], owns: false))
            XCTAssertFalse(permits([action], role: "AXGroup"))
        }
        for action in ["AXPress", "AXConfirm", "AXCancel", "AXScrollToBeginning", "AXScrollCustom"] {
            XCTAssertFalse(permits(directions + [action]))
        }
    }

    func testFocusedReturnRequiresEnabledOrOmittedAttributeAndWritableText() {
        let accepts = SkydiveFocusedReturn.acceptsInput(status:enabled:writable:)
        XCTAssertTrue(accepts(.success, true, true))
        XCTAssertFalse(accepts(.success, false, true))
        XCTAssertFalse(accepts(.success, nil, true))
        for status: AXError in [.noValue, .attributeUnsupported] {
            XCTAssertTrue(accepts(status, nil, true))
            XCTAssertFalse(accepts(status, nil, false))
        }
        for status: AXError in [.failure, .cannotComplete, .invalidUIElement, .apiDisabled] {
            XCTAssertFalse(accepts(status, nil, true))
        }
    }

    func testVoiceLayoutWaitsOnlyForTheOriginalCompanion() throws {
        let verify = SkydiveAccessibilityHelper.voiceLayoutReady(original:current:main:matching:paired:)
        XCTAssertTrue(try verify([1, 2], [2, 1], 1, 2, true))
        XCTAssertTrue(try verify([1], [1], 1, 1, true))
        XCTAssertFalse(try verify([1, 2], [1, 2], 1, 1, false))
        XCTAssertFalse(try verify([1, 2], [1], 1, 1, true))
        XCTAssertThrowsError(try verify([1, 2], [2], 1, 1, true))
        XCTAssertThrowsError(try verify([1, 2], [1, 3], 1, 1, false))
        XCTAssertThrowsError(try verify([1, 2], [1, 2], 1, 2, false))
        XCTAssertThrowsError(try verify([1, 2], [1, 2], 1, 0, false))
        XCTAssertThrowsError(try verify([1, 2], [1, 1], 1, 2, true))
        XCTAssertThrowsError(try verify([1, 2], [1, 2, 3], 1, 3, true))
    }

    func testVoiceLayoutInterruptionRequiresANewStableInterval() {
        var readiness = SkydiveReturnReadiness()
        XCTAssertEqual(readiness.observe(nil, exact: true, elapsed: .zero), .unstableText)
        readiness.interruptLayout()
        XCTAssertEqual(readiness.observe(nil, exact: true, elapsed: .milliseconds(300)), .unstableText)
        XCTAssertEqual(readiness.observe(nil, exact: true, elapsed: .milliseconds(419)), .unstableText)
        XCTAssertNil(readiness.observe(nil, exact: true, elapsed: .milliseconds(420)))
        XCTAssertEqual(readiness.observe(.lostFocus, exact: true, elapsed: .milliseconds(430)), .lostFocus)
        readiness.interruptLayout()
        XCTAssertEqual(readiness.observe(nil, exact: true, elapsed: .seconds(1)), .lostFocus)
    }

    func testVoiceLayoutCanRecoverOnlyBeforeDispatchAndNeverRewrites() async throws {
        let editor = TestCommandEditor()
        editor.sendEnabled = false
        editor.hasVoiceControls = true
        editor.claimWrite = {}
        var sawGap = false
        var sawNewStabilityInterval = false
        editor.onReturnInspection = { state in
            if state == .ready && !sawGap {
                sawGap = true
                return .ambiguousWindow
            }
            if sawGap && state == .stabilizing { sawNewStabilityInterval = true }
            return nil
        }
        let result = try await SkydiveCommandDelivery.send(
            "填充后原窗口变宽", to: editor, directOnly: true, allowFocusedReturn: true
        ) {}
        XCTAssertTrue(sawGap && sawNewStabilityInterval)
        XCTAssertTrue(result.confirmed)
        XCTAssertEqual(editor.writes, [.axSelectedText])
        XCTAssertEqual(editor.returns, 1)
    }

    func testVoiceLayoutNeverRetriesOnChangeOrDispatchFailure() async throws {
        for scenario in ["focus", "draft", "late", "post"] {
            let editor = TestCommandEditor()
            editor.sendEnabled = false
            editor.hasVoiceControls = true
            editor.claimWrite = {}
            var readyReads = 0
            if scenario == "focus" { editor.lostFocusAtRead = 2 }
            if scenario == "post" { editor.finalFocusBlock = .ambiguousWindow }
            editor.onReturnInspection = { [weak editor] state in
                if state == .ready { readyReads += 1 }
                if scenario == "draft" { editor?.value = "用户修改" }
                return scenario == "post" ? nil : .ambiguousWindow
            }
            do {
                _ = try await SkydiveCommandDelivery.send(
                    "原指令", to: editor, timeout: .milliseconds(240), directOnly: true,
                    allowFocusedReturn: true
                ) {}
                XCTFail("A changed or unverified composer cannot receive Return")
            } catch let error as SkydiveBridgeError {
                let expected: SkydiveSubmissionBlock = scenario == "focus" ? .lostFocus :
                    scenario == "draft" ? .changedText : .ambiguousWindow
                XCTAssertEqual(error, .injectionFailed("已写入，" + expected.detail + "，未发送"))
            }
            XCTAssertEqual(readyReads, scenario == "post" ? 1 : 0)
            XCTAssertEqual(editor.writes, [.axSelectedText])
            XCTAssertEqual(editor.attempts, 0)
            XCTAssertEqual(editor.value, scenario == "draft" ? "用户修改" : "原指令")
        }
    }

    func testFocusedReturnNeverReclaimsLostFocus() async throws {
        for hideOnFocusLoss in [false, true] {
            let editor = TestCommandEditor()
            editor.hasVoiceControls = true
            editor.sendEnabled = false
            editor.lostFocusAtRead = 2
            editor.hideOnFocusLoss = hideOnFocusLoss
            do {
                _ = try await SkydiveCommandDelivery.send(
                    "焦点切换", to: editor, timeout: .milliseconds(270), allowFocusedReturn: true
                ) {}
                XCTFail("The original focus was lost before Return")
            } catch let error as SkydiveBridgeError {
                XCTAssertEqual(error, .injectionFailed("已写入，输入框已失焦，未发送"))
            }
            XCTAssertEqual(editor.attempts, 0)
            XCTAssertEqual(editor.value, "焦点切换")
        }
    }

    func testFocusedReturnRequiresNewAXWriteAndStableTextThenSubmitsOnce() async throws {
        let editor = TestCommandEditor()
        editor.sendEnabled = false
        editor.hasVoiceControls = true
        editor.consumed = false
        let receipt = try await SkydiveCommandDelivery.send(
            "核对记录", to: editor, timeout: .milliseconds(280), directOnly: true, allowFocusedReturn: true
        ) {}
        XCTAssertEqual(receipt.submissionMethod, .targetedReturn)
        XCTAssertFalse(receipt.confirmed)
        XCTAssertEqual(editor.writes, [.axSelectedText])
        XCTAssertEqual(editor.returns, 1)
        XCTAssertEqual(editor.attempts, 1)
    }

    func testButtonKeepsPriorityAndAnUnconfirmedPressNeverFallsBackToReturn() async throws {
        let editor = TestCommandEditor()
        editor.hasVoiceControls = true
        editor.consumed = false
        let receipt = try await SkydiveCommandDelivery.send(
            "核对记录", to: editor, timeout: .milliseconds(170), allowFocusedReturn: true
        ) {}
        XCTAssertEqual(receipt.submissionMethod, .axPress)
        XCTAssertFalse(receipt.confirmed)
        XCTAssertEqual(editor.attempts, 1)
        XCTAssertEqual(editor.returns, 0)
    }

    func testNoReturnForUnverifiedPreexistingPanelsOrCompatibilityTyping() async throws {
        for method: SkydiveDeliveryMethod in [.axSelectedText, .targetedUnicode] {
            let editor = TestCommandEditor()
            editor.sendEnabled = false
            editor.hasVoiceControls = true
            editor.supportedMethod = method
            do {
                _ = try await SkydiveCommandDelivery.send(
                    "新指令", to: editor, timeout: .milliseconds(180), allowFocusedReturn: method == .targetedUnicode
                ) {}
                XCTFail("Return requires a verified panel and a new AX write")
            } catch let error as SkydiveBridgeError {
                let reason: SkydiveSubmissionBlock = method == .targetedUnicode ? .compatibilityWrite : .existingSession
                XCTAssertEqual(error, .injectionFailed("已写入，\(reason.detail)，未发送"))
            }
            XCTAssertEqual(editor.attempts, 0)
        }
    }

    func testFocusedReturnRechecksMicrophoneNextToPosting() async throws {
        let editor = TestCommandEditor()
        editor.sendEnabled = false
        editor.hasVoiceControls = true
        var checksAfterWrite = 0
        do {
            _ = try await SkydiveCommandDelivery.send("新指令", to: editor, allowFocusedReturn: true) {
                if !editor.writes.isEmpty {
                    checksAfterWrite += 1
                    if checksAfterWrite == 2 { throw SkydiveBridgeError.injectionFailed("麦克风占用") }
                }
            }
            XCTFail("A late microphone conflict must prevent the key event")
        } catch let error as SkydiveBridgeError {
            XCTAssertEqual(error, .injectionFailed("麦克风占用"))
        }
        XCTAssertEqual(editor.attempts, 0)
        XCTAssertEqual(editor.writes, [.axSelectedText])
    }

    private func assertRefusesDelivery(
        _ command: String,
        editor: TestCommandEditor,
        beforeAction: () throws -> Void = {},
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await SkydiveCommandDelivery.send(
                command, to: editor, timeout: .zero, beforeAction: beforeAction
            )
            XCTFail("Unexpectedly submitted an unverified command", file: file, line: line)
        } catch {
            XCTAssertTrue(error is SkydiveBridgeError, file: file, line: line)
        }
        XCTAssertEqual(editor.attempts, 0, file: file, line: line)
    }
}

extension SkydiveBridgeTests {
    func testLauncherInputSettingOverridesLegacyVoiceBoolean() {
        for legacy: Bool? in [nil, true, false] {
            for mode in ["text", "TEXT", "voice", "voiceWithEditor"] {
                let diagnostic = SkydiveDiagnostics(
                    isInstalled: true, launcherInputSetting: mode, opensWithVoiceSetting: legacy,
                    accessibilityGranted: true, microphoneGranted: true, state: .visible
                )
                XCTAssertEqual(diagnostic.recommendsTextModeSwitch, mode.lowercased() != "text")
            }
            XCTAssertEqual(SkydiveDiagnostics.prefersVoice(nil, legacy: legacy), legacy == true)
            XCTAssertFalse(SkydiveDiagnostics.prefersVoice("future-mode", legacy: legacy))
        }
    }

    func testVisibleTextRequiresUniqueWritableEditorButAllowsTheRestingWindow() {
        var editor = backdropReport()
        editor.launcherWindowsVerified = true
        editor.textAreaCount = 1
        editor.usableTextAreaCount = 1
        editor.focused = false
        editor.ownerMatches = true
        editor.ancestorMatches = true
        editor.valueWritable = true
        XCTAssertTrue(editor.hasVerifiedTextEditor)
        XCTAssertFalse(editor.hasVerifiedVoiceEditor)
        XCTAssertTrue(editor.hasSoleEmptyBackdrop)
        let changes: [(inout SkydiveEditorDiagnostics) -> Void] = [
            { $0.hasLauncherLayer = false }, { $0.launcherWindowsVerified = false },
            { $0.textAreaCount = 2 }, { $0.usableTextAreaCount = 0 },
            { $0.ownerMatches = nil }, { $0.ancestorMatches = false },
            { $0.valueWritable = false }
        ]
        for change in changes {
            var other = editor
            change(&other)
            XCTAssertFalse(other.hasVerifiedTextEditor)
        }
    }

    func testIdleBarRequiresAnExplicitlyEmptyRecognizedEditor() throws {
        for label in ["Control computer", "控制电脑", "控制计算机", "控制電腦"] {
            try SkydiveIdleBar.requireEmpty(value: "", count: 0, placeholder: label)
        }
        for label: String? in [nil, "", "Resume", "Control computer · Paused", "继续任务", "额度已用完"] {
            XCTAssertThrowsError(try SkydiveIdleBar.requireEmpty(value: "", count: 0, placeholder: label))
        }
        for count: Int? in [nil, -1, 1] {
            XCTAssertThrowsError(try SkydiveIdleBar.requireEmpty(value: "", count: count, placeholder: "Control computer"))
        }
        XCTAssertThrowsError(try SkydiveIdleBar.requireEmpty(value: nil, count: 0, placeholder: "Control computer"))
    }

    func testIdleBarPreservesWhitespaceInvisibleCharactersAndPlaceholderLikeDrafts() {
        for draft in [" ", "\r\n", "\u{200B}", "\u{FEFF}", "Control computer", "原有草稿"] {
            for count in [0, draft.utf16.count] {
                XCTAssertThrowsError(try SkydiveIdleBar.requireEmpty(
                    value: draft, count: count, placeholder: "Control computer"
                )) { error in
                    XCTAssertEqual(error as? SkydiveBridgeError, SkydiveIdleBar.draft)
                }
            }
        }
    }

    func testDormantBarRequiresTheSameTwoLaunchersAndCenteredRestingSurface() throws {
        let main = CGRect(x: -600, y: 120, width: 509, height: 116)
        let companion = CGRect(x: -543, y: 101, width: 397, height: 169)
        let bar = CGRect(x: -466, y: 160, width: 240, height: 36)
        var visible = SkydiveStateMonitor.VisibleWindows(
            snapshot: .init(hasOnscreenLauncherLayer: true), launcherFrames: [main, companion],
            working: [], launcherIDs: [13, 14]
        )
        func surface(pid: pid_t, rect: CGRect) -> SkydiveIdleBar.Surface? {
            .init(pid: pid, visible: visible, frame: main, auxiliary: companion, bar: rect)
        }
        let original = try XCTUnwrap(surface(pid: 42, rect: bar))
        XCTAssertEqual(original.windowID, 13)
        XCTAssertTrue(original.matches(try XCTUnwrap(surface(pid: 42, rect: bar))))
        let clipped = CGRect(x: -543, y: 0, width: 397, height: 166)
        let clippedPair = SkydiveStateMonitor.VisibleWindows(
            snapshot: .init(hasOnscreenLauncherLayer: true), launcherFrames: [main, clipped],
            working: [], launcherIDs: [13, 14]
        )
        XCTAssertNotNil(SkydiveIdleBar.Surface(
            pid: 42, visible: clippedPair, frame: main, auxiliary: clipped, bar: bar
        ))
        XCTAssertFalse(original.matches(try XCTUnwrap(surface(pid: 43, rect: bar))))
        XCTAssertNil(surface(pid: 42, rect: bar.offsetBy(dx: 26, dy: 0)))
        XCTAssertNil(surface(pid: 42, rect: bar.insetBy(dx: 0, dy: 3)))
        visible.launcherIDs = [18, 14]
        XCTAssertFalse(original.matches(try XCTUnwrap(surface(pid: 42, rect: bar))))
        visible.launcherIDs = [13, 13]
        XCTAssertNil(surface(pid: 42, rect: bar))
        visible.launcherIDs = [13, 14]
        visible.querySucceeded = false
        XCTAssertNil(surface(pid: 42, rect: bar))
        visible = .init(snapshot: .init(hasOnscreenLauncherLayer: true, hasOnscreenWorkingLayer: true),
                        launcherFrames: [main, companion], working: [.init(id: 15, layer: 102, frame: main)],
                        launcherIDs: [13, 14])
        XCTAssertNil(surface(pid: 42, rect: bar))
    }

    func testIdleBarRevealUsesOnlyPassiveBarCenter() throws {
        let frame = CGRect(x: -509, y: 5, width: 509, height: 116)
        let auxiliary = CGRect(x: -453, y: 0, width: 397, height: 166)
        let bar = CGRect(x: -374, y: 45, width: 240, height: 36)
        let visible = SkydiveStateMonitor.VisibleWindows(
            snapshot: .init(hasOnscreenLauncherLayer: true), launcherFrames: [frame, auxiliary],
            working: [], launcherIDs: [51, 52]
        )
        let dormant = try XCTUnwrap(SkydiveIdleBar.Surface(
            pid: 42, visible: visible, frame: frame, auxiliary: auxiliary, bar: bar
        ))
        XCTAssertEqual(dormant.center, CGPoint(x: bar.midX, y: bar.midY))
    }

    func testIdleBarRevealAndMicrophoneRequestAreIndependentAndCannotRepeat() {
        let token = SkydiveReceiptObservation()
        XCTAssertTrue(token.beginIdleBarReveal())
        XCTAssertFalse(token.beginIdleBarReveal())
        XCTAssertFalse(token.beginVoicePreparation())
        XCTAssertFalse(token.canPrepareVoice)
        XCTAssertTrue(token.beginIdleVoicePreparation())
        XCTAssertFalse(token.beginIdleBarReveal())
        XCTAssertFalse(token.beginIdleVoicePreparation())
        XCTAssertTrue(token.canPrepareVoice)
        XCTAssertFalse(token.didBeginNewLaunch)
    }

    func testIdleBarNativeHideIsNotStopSendOrAnAmbiguousButton() {
        let hide = "Stop and hide composer"
        XCTAssertTrue(SkydiveIdleBar.isHideButton(description: hide, help: hide, otherLabels: [""]))
        XCTAssertFalse(SkydiveIdleBar.isHideButton(description: nil, help: hide, otherLabels: []))
        XCTAssertFalse(SkydiveIdleBar.isHideButton(description: hide, help: nil, otherLabels: []))
        for label in ["Stop Skydive", "Speak to Skydive", "Resume", "Mute microphone",
                      "Send this request to Skydive", "Stop and hide composer now"] {
            XCTAssertFalse(SkydiveIdleBar.isHideButton(description: label, help: hide, otherLabels: []))
            XCTAssertFalse(SkydiveIdleBar.isHideButton(description: hide, help: label, otherLabels: []))
            XCTAssertFalse(SkydiveIdleBar.isHideButton(description: hide, help: hide, otherLabels: [label]))
        }
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel(hide))
        XCTAssertNil(SkydiveAccessibilityHelper.voiceControl(hide))
    }

    func testIdleVoiceFocusRequiresMatchingWindowAndItsExactFocusedElement() {
        typealias Focus = SkydiveAccessibilityHelper.Editor.ActivationFocus
        func resolve(_ key: Bool, _ hasFocus: Bool, _ window: Bool?, _ field: Bool, _ root: Bool) -> Focus? {
            Focus.confirmed(windowMatches: key, fieldFocused: hasFocus, windowFocused: window,
                            focusedIsField: field, focusedIsWindow: root)
        }
        XCTAssertEqual(resolve(true, true, false, true, false), .editor)
        XCTAssertEqual(resolve(true, true, nil, true, false), .editor)
        XCTAssertEqual(resolve(true, false, true, false, true), .window)
        XCTAssertNil(resolve(false, true, true, true, false))
        XCTAssertNil(resolve(true, false, false, true, false))
        XCTAssertNil(resolve(true, true, true, false, false))
        XCTAssertNil(resolve(true, true, true, true, true))
        XCTAssertNil(resolve(true, false, nil, false, true))
        XCTAssertNil(resolve(true, false, false, false, true))
    }

    func testVoiceConnectionTimeoutEndsAuthorizationButPreservesAProvenUnwrittenFailure() throws {
        let token = SkydiveReceiptObservation()
        XCTAssertTrue(token.beginIdleVoicePreparation())
        let deadline = try XCTUnwrap(token.preparationDeadline)
        token.finishEmptyConnectionTimeout(now: deadline - .milliseconds(1))
        XCTAssertTrue(token.canPrepareVoice)
        token.finishEmptyConnectionTimeout(now: deadline)
        token.endVoicePreparation()
        XCTAssertTrue(token.failedBeforeWrite)
        XCTAssertTrue(token.preparationExpired)
        XCTAssertFalse(token.canPrepareVoice)
        XCTAssertFalse(token.beginIdleVoicePreparation())
        XCTAssertFalse(token.beginVoicePreparation())
        XCTAssertThrowsError(try token.authorizeVoiceDelivery())
        XCTAssertThrowsError(try token.beginSubmission())
        XCTAssertEqual(SkydiveIdleBar.voiceTimeout.errorDescription,
                       "Skydive 语音连接超时，未发送。请检查麦克风权限和连接")
        XCTAssertNotEqual(SkydiveIdleBar.voiceTimeout, SkydiveBridgeError.notClosed(current: .working))
        token.invalidate()
        XCTAssertFalse(token.failedBeforeWrite)
    }

    func testVoiceConnectionTimeoutNeverRevivesAnInterruptedRecordingOrWriteAttempt() throws {
        for event in ["interruption", "recording", "write", "authorized"] {
            let token = SkydiveReceiptObservation()
            XCTAssertTrue(token.beginIdleVoicePreparation())
            let deadline = try XCTUnwrap(token.preparationDeadline)
            switch event {
            case "interruption": token.invalidate()
            case "recording": XCTAssertTrue(token.observeVoiceCapture())
            case "write":
                try token.authorizeVoiceDelivery()
                XCTAssertTrue(token.beginWriteAttempt())
            default: try token.authorizeVoiceDelivery()
            }
            token.finishEmptyConnectionTimeout(now: deadline)
            token.endVoicePreparation()
            XCTAssertFalse(token.failedBeforeWrite)
            XCTAssertFalse(token.canPrepareVoice)
        }
    }

    func testIdleVoiceRequiresSpeakingAndStableEditorInsteadOfClickReceipt() throws {
        let start = ContinuousClock.now
        var connection = SkydiveIdleBar.Connection()
        XCTAssertFalse(try connection.ready(.typing, focused: nil, now: start))
        XCTAssertFalse(try connection.ready(.connecting, focused: nil, now: start + .seconds(1)))
        XCTAssertFalse(try connection.ready(.speaking, focused: nil, now: start + .seconds(2)))
        XCTAssertFalse(try connection.ready(.speaking, focused: false, now: start + .seconds(3)))
        XCTAssertFalse(try connection.ready(.speaking, focused: true, now: start + .milliseconds(3_099)))
        XCTAssertTrue(try connection.ready(.speaking, focused: true, now: start + .milliseconds(3_100)))
        XCTAssertThrowsError(try connection.ready(.speaking, focused: false, now: start + .seconds(4)))
    }

    func testIdleVoiceRestartsTheFullIntervalAfterAnAXGapAt109Milliseconds() throws {
        let start = ContinuousClock.now
        var connection = SkydiveIdleBar.Connection()
        XCTAssertFalse(try connection.ready(.speaking, focused: true, now: start))
        // The first poll past the threshold cannot prove focus. It cannot be
        // counted as a stable sample, even if the next poll sees the same field.
        XCTAssertFalse(try connection.ready(.speaking, focused: nil, now: start + .milliseconds(109)))
        XCTAssertFalse(try connection.ready(.speaking, focused: true, now: start + .milliseconds(144)))
        XCTAssertFalse(try connection.ready(.speaking, focused: true, now: start + .milliseconds(243)))
        XCTAssertTrue(try connection.ready(.speaking, focused: true, now: start + .milliseconds(244)))
        connection.interruptStability()
        XCTAssertFalse(try connection.ready(.speaking, focused: true, now: start + .milliseconds(353)))
        XCTAssertTrue(try connection.ready(.speaking, focused: true, now: start + .milliseconds(453)))
    }

    func testIdleVoiceInterruptingStabilityDoesNotForgetAnObservedTakeover() throws {
        let start = ContinuousClock.now
        for mode in [SkydiveFocusedReturn.Mode.muted, .typing, .connecting, .speaking] {
            var connection = SkydiveIdleBar.Connection()
            XCTAssertFalse(try connection.ready(.speaking, focused: true, now: start))
            connection.interruptStability()
            XCTAssertThrowsError(try connection.ready(mode, focused: false, now: start + .seconds(1)))
        }
    }

    func testIdleVoiceRebindingRequiresTheOldEditorToBeGoneFromTheOriginalWindow() {
        func allows(sameWindow: Bool = true, originalInTree: Bool = false, user: Bool = false,
                    speaking: Bool = true, expanded: Bool = false) -> Bool {
            SkydiveIdleBar.canRebind(sameWindow: sameWindow, originalInTree: originalInTree,
                                     userIntervened: user, speaking: speaking, expanded: expanded)
        }
        XCTAssertTrue(allows())
        XCTAssertTrue(allows(speaking: false, expanded: true))
        XCTAssertFalse(allows(speaking: false))
        for expanded in [true, false] {
            XCTAssertFalse(allows(sameWindow: false, expanded: expanded))
            XCTAssertFalse(allows(originalInTree: true, expanded: expanded))
            XCTAssertFalse(allows(user: true, expanded: expanded))
        }
    }

    func testReexportedVoiceWindowRequiresAnUnchangedEditorAndNoUserInput() {
        func accepts(sameNumber: Bool = true, oldGone: Bool = true, sameField: Bool = true,
                     trusted: Bool = true, userInput: Bool = false) -> Bool {
            SkydiveVoiceTransition.canRebindWindow(
                sameNumber: sameNumber, oldWindowGone: oldGone, sameField: sameField,
                completeOwner: trusted, inputObserved: userInput
            )
        }
        XCTAssertTrue(accepts())
        XCTAssertFalse(accepts(sameNumber: false))
        XCTAssertFalse(accepts(oldGone: false))
        XCTAssertFalse(accepts(sameField: false))
        XCTAssertFalse(accepts(trusted: false))
        XCTAssertFalse(accepts(userInput: true))
    }

    func testRemountedVoiceEditorMustRegainStabilityAndCannotRevertToText() throws {
        let start = ContinuousClock.now
        var connection = SkydiveIdleBar.Connection()
        XCTAssertFalse(try connection.ready(.speaking, focused: true, now: start))
        connection.remounted()
        XCTAssertFalse(try connection.ready(.speaking, focused: false, now: start + .milliseconds(109)))
        XCTAssertFalse(try connection.ready(.speaking, focused: true, now: start + .milliseconds(208)))
        XCTAssertTrue(try connection.ready(.speaking, focused: true, now: start + .milliseconds(209)))
        connection.remounted()
        XCTAssertThrowsError(try connection.ready(.typing, focused: true, now: start + .seconds(1)))
    }

    func testVoiceWaitingDiagnosticsAreAnonymousOrderedAndOptional() throws {
        typealias Wait = SkydiveIdleBar.Wait
        let legacy = try JSONEncoder().encode(SkydiveEditorDiagnostics())
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("voiceTransitions"))
        var report = try JSONDecoder().decode(SkydiveEditorDiagnostics.self, from: legacy)
        XCTAssertNil(report.voiceTransitions)
        report.voiceTransitions = [Wait.backdrop.rawValue, Wait.remounted.rawValue, Wait.focus.rawValue]
        let encoded = try JSONEncoder().encode(report)
        XCTAssertEqual(try JSONDecoder().decode(SkydiveEditorDiagnostics.self, from: encoded), report)
        let history: Set<Wait> = [.focus, .remounted, .backdrop, .stability]
        let error = SkydiveIdleBar.waitTimeout(.focus, history: history)
        let detail = try XCTUnwrap(error.errorDescription)
        XCTAssertTrue(detail.contains("焦点"))
        XCTAssertTrue(detail.contains("未发送"))
        XCTAssertTrue(detail.contains("背景窗口、输入框重建"))
        XCTAssertNotEqual(error, SkydiveIdleBar.voiceTimeout)
        XCTAssertNotEqual(error, SkydiveIdleBar.voiceChanged)
        XCTAssertEqual(Set(Wait.allCases.compactMap {
            SkydiveIdleBar.waitTimeout($0, history: []).errorDescription
        }).count, Wait.allCases.count)
    }

    func testIdleVoiceBlocksMuteConflictAndReversionToTyping() throws {
        XCTAssertEqual(SkydiveAccessibilityHelper.voiceControl("Unmute microphone"), "unmute microphone")
        XCTAssertNil(SkydiveAccessibilityHelper.voiceControl("Unmute microphone and resume"))
        let start = ContinuousClock.now
        for mode in [SkydiveFocusedReturn.Mode.muted, .connecting, .typing] {
            var connection = SkydiveIdleBar.Connection()
            XCTAssertFalse(try connection.ready(.muted, focused: true, now: start))
            XCTAssertFalse(try connection.ready(.speaking, focused: true, now: start))
            XCTAssertThrowsError(try connection.ready(mode, focused: true, now: start + .seconds(1)))
            XCTAssertFalse(SkydiveFocusedReturn.Mode.speaking.accepts(mode, requireSpeaking: true))
            XCTAssertThrowsError(try RealSkydiveBridge.checkNewVoiceInput(.busy, mode: mode, authorized: true))
        }
        XCTAssertTrue(SkydiveFocusedReturn.Mode.speaking.accepts(.speaking, requireSpeaking: true))
    }

    func testSpeakingAfterFreshLaunchUsesSameDeadlineAndNoSecondRequest() throws {
        let token = SkydiveReceiptObservation()
        XCTAssertTrue(token.beginVoicePreparation())
        let end = try XCTUnwrap(token.preparationDeadline)
        XCTAssertTrue(token.beginIdleVoicePreparation())
        XCTAssertEqual(token.preparationDeadline, end)
        XCTAssertTrue(token.didBeginNewLaunch)
        XCTAssertTrue(token.didRequestVoice)
        XCTAssertFalse(token.beginIdleVoicePreparation())
        try token.authorizeVoiceDelivery()
        XCTAssertFalse(token.beginIdleVoicePreparation())
        XCTAssertFalse(token.beginVoicePreparation())
    }

    func testIdleVoiceCannotBeginAfterAnyWriteOrInterruption() {
        let written = SkydiveReceiptObservation()
        written.beginWriteAttempt()
        XCTAssertFalse(written.beginIdleVoicePreparation())
        let stopped = SkydiveReceiptObservation()
        stopped.invalidate()
        XCTAssertFalse(stopped.beginIdleVoicePreparation())
        XCTAssertNotEqual(SkydiveIdleBar.unavailable, SkydiveIdleBar.voicePending)
        XCTAssertNotEqual(SkydiveIdleBar.voiceChanged, SkydiveIdleBar.focusUnavailable)
        XCTAssertNotEqual(SkydiveIdleBar.draft, SkydiveIdleBar.revealFailed)
    }

    func testFreshLaunchCannotFallBackToGlobalShortcutOrAnotherProcess() throws {
        var wait = SkydiveLauncherWait(reopenedPID: 123, timeoutMs: 1_500, allowShortcut: false, closedPID: 123)
        XCTAssertEqual(try wait.step(
            pid: 123, windows: .init(), microphone: .idle, elapsed: .milliseconds(800)
        ), .waiting)
        XCTAssertThrowsError(try wait.step(
            pid: 456, windows: .init(hasOnscreenLauncherLayer: true), microphone: .idle, elapsed: .milliseconds(900)
        ))
        XCTAssertThrowsError(try wait.step(
            pid: 123, windows: .init(), microphone: .idle, elapsed: .milliseconds(1_500)
        ))
    }

    func testVisibleTextRejectsAnyAdditionalOrUnverifiedWorkSurface() {
        let changes: [(inout SkydiveEditorDiagnostics) -> Void] = [
            { $0.workingLayerCount = 2 }, { $0.hasLauncherLayer = false },
            { $0.backdropLayerCount = 0 }, { $0.backdropCoversDisplay = false },
            { $0.backdropIsDialog = nil }, { $0.backdropFocused = true },
            { $0.backdropVerified = false }, { $0.backdropChildCount = 1 },
            { $0.targetHasOutput = true }, { $0.targetHasOutput = nil }
        ]
        for change in changes {
            var report = backdropReport()
            change(&report)
            XCTAssertFalse(report.hasSoleEmptyBackdrop)
        }
    }

    func testVisibleTextOnlyRequestsFocusFromTheEditorsOwnRestingWindow() {
        let resolve = SkydiveFocusedReturn.TextFocus.resolve
        XCTAssertEqual(resolve(true, true, true, false, false), .editor)
        XCTAssertEqual(resolve(false, true, false, true, true), .restingWindow)
        XCTAssertEqual(resolve(false, true, false, true, false), .blocked)
        XCTAssertEqual(resolve(false, true, false, false, true), .blocked)
        XCTAssertEqual(resolve(false, false, false, true, true), .blocked)
        XCTAssertEqual(resolve(true, false, true, false, true), .blocked)
        XCTAssertEqual(resolve(false, true, true, false, true), .blocked)
        XCTAssertEqual(resolve(true, true, false, true, true), .blocked)
        XCTAssertEqual(resolve(nil, true, false, true, true), .blocked)
        XCTAssertEqual(resolve(true, true, true, true, true), .blocked)
    }

    func testVisibleTextSubmitsOnlyOurNewExactWriteThenProtectsSubsequentDraft() async throws {
        let editor = TestCommandEditor()
        editor.hasVoiceControls = true
        editor.sendEnabled = false
        let message = "整理明天安排 09:15 🗓️"
        let receipt = try await SkydiveCommandDelivery.send(
            message, to: editor, directOnly: true, allowFocusedReturn: true
        ) {}
        XCTAssertTrue(receipt.confirmed)
        XCTAssertEqual(receipt.submissionMethod, .targetedReturn)
        XCTAssertTrue(editor.value?.utf8.elementsEqual(message.utf8) == true)
        editor.value = "  \n"
        do {
            _ = try await SkydiveCommandDelivery.send(
                "第二句", to: editor, directOnly: true, allowFocusedReturn: true
            ) {}
            XCTFail("Whitespace is an existing draft")
        } catch let error as SkydiveBridgeError {
            XCTAssertEqual(error, .injectionFailed("已保留 Skydive 草稿，未发送"))
        }
        XCTAssertEqual(editor.value, "  \n")
        XCTAssertEqual(editor.writes, [.axSelectedText])
        XCTAssertEqual(editor.returns, 1)
    }

    func testVoicePreparationRequiresTwoMatchingColdOrClosedObservations() throws {
        typealias Observation = (state: SkydiveState, pid: pid_t?)
        let starts: [Observation] = [(.notRunning, nil), (.closed, 123)]
        let invalid: [Observation] = [
            (.notInstalled, nil), (.visible, 123), (.working, 123),
            (.closed, nil), (.closed, 0), (.notRunning, 123)
        ]
        let observations: [Observation] = starts + invalid + [(.closed, 456)]
        for initial in starts {
            for latest in observations {
                let token = SkydiveReceiptObservation()
                if initial == latest {
                    try RealSkydiveBridge.beginPreparation(token, initial: initial, latest: latest)
                    XCTAssertTrue(token.canPrepareVoice)
                    token.endVoicePreparation()
                    XCTAssertFalse(token.canPrepareVoice)
                } else {
                    XCTAssertThrowsError(try RealSkydiveBridge.beginPreparation(token, initial: initial, latest: latest))
                    XCTAssertFalse(token.canPrepareVoice)
                }
            }
        }
        for frozen in invalid {
            let token = SkydiveReceiptObservation()
            XCTAssertThrowsError(try RealSkydiveBridge.beginPreparation(token, initial: frozen, latest: frozen))
            XCTAssertFalse(token.canPrepareVoice)
        }
    }

    func testVoicePreparationOnlyObservesSystemCaptureForTheFreshAuthorizedPID() throws {
        let visible = SkydiveWindowLayerSnapshot(hasOnscreenLauncherLayer: true)
        var wait = SkydiveLauncherWait(reopenedPID: 123, timeoutMs: 1_500, closedPID: 123)
        XCTAssertEqual(try wait.step(
            pid: 123, windows: .init(), microphone: .systemCaptureBusy,
            elapsed: .milliseconds(550), preparing: true
        ), .waiting)
        XCTAssertEqual(try wait.step(
            pid: 123, windows: .init(), microphone: .idle, elapsed: .milliseconds(700)
        ), .waiting)
        XCTAssertEqual(try wait.step(
            pid: 123, windows: visible, microphone: .systemCaptureBusy,
            elapsed: .milliseconds(930), preparing: true
        ), .ready(123))
        let invalid: [(pid_t?, Bool)] = [(nil, true), (456, true), (123, false)]
        for (pid, preparing) in invalid {
            XCTAssertThrowsError(try wait.step(
                pid: pid, windows: visible, microphone: .systemCaptureBusy,
                elapsed: .milliseconds(950), preparing: preparing
            ))
        }
        for input: CoreAudioInputActivity in [.busy, .unavailable] {
            XCTAssertThrowsError(try wait.step(
                pid: 123, windows: visible, microphone: input, elapsed: .milliseconds(980), preparing: true
            ))
        }
        var between = SkydiveLauncherWait(reopenedPID: 123, timeoutMs: 1_500, closedPID: 123)
        XCTAssertEqual(try between.step(
            pid: 123, windows: .init(), microphone: .idle, elapsed: .milliseconds(510),
            preparing: true, capturedBetweenPolls: true
        ), .waiting)
    }

    func testNewVoiceDeliveryIsBoundToTheActiveEditorAndOneAuthorizedLaunch() {
        let check = RealSkydiveBridge.checkNewVoiceInput
        for input: CoreAudioInputActivity in [.idle, .targetOnly, .systemCaptureBusy] {
            for mode: SkydiveFocusedReturn.Mode in [.connecting, .speaking] {
                XCTAssertNoThrow(try check(input, mode, true))
                XCTAssertThrowsError(try check(input, mode, false))
            }
            XCTAssertThrowsError(try check(input, .typing, true))
        }
        for input: CoreAudioInputActivity in [.busy, .unavailable] {
            for mode: SkydiveFocusedReturn.Mode in [.connecting, .speaking, .typing] {
                XCTAssertThrowsError(try check(input, mode, true))
            }
        }
    }

    func testAnEditorCanFinishConnectingButCannotStartAnotherVoiceSession() {
        typealias Mode = SkydiveFocusedReturn.Mode
        for mode: Mode in [.typing, .connecting, .speaking] {
            XCTAssertTrue(mode.accepts(mode))
            XCTAssertTrue(mode.accepts(.typing))
            XCTAssertFalse(mode.accepts(nil))
        }
        XCTAssertTrue(Mode.connecting.accepts(.speaking))
        XCTAssertFalse(Mode.speaking.accepts(.connecting))
        XCTAssertFalse(Mode.typing.accepts(.connecting))
        XCTAssertFalse(Mode.typing.accepts(.speaking))
    }

    func testFoldedListeningAcceptsOnlyPassiveDecorationsWithoutChildControls() {
        for role in ["AXStaticText", "AXImage", "AXUnknown"] {
            XCTAssertTrue(SkydiveFocusedReturn.isFoldedDecoration(role: role, actions: [], leaf: true))
            XCTAssertFalse(SkydiveFocusedReturn.isFoldedDecoration(role: role, actions: [], leaf: false))
            for action in ["AXPress", "AXConfirm", "AXShowMenu", "AXCustom"] {
                XCTAssertFalse(SkydiveFocusedReturn.isFoldedDecoration(role: role, actions: [action], leaf: true))
            }
        }
        for role in ["AXButton", "AXTextField", "AXTextArea", "AXLink", "AXCheckBox", "AXGroup"] {
            XCTAssertFalse(SkydiveFocusedReturn.isFoldedDecoration(role: role, actions: [], leaf: true))
        }
    }

    func testFoldedExpandRequiresMatchingIdentityButNotHelpOrLayout() {
        let verify = SkydiveFocusedReturn.isExpandButton
        let english = "Expand voice input" as NSString
        let chinese = "展开语音输入" as NSString
        XCTAssertTrue(verify([kAXDescriptionAttribute: english]))
        XCTAssertTrue(verify([kAXDescriptionAttribute: chinese, kAXHelpAttribute: english]))
        XCTAssertFalse(verify([kAXHelpAttribute: english]))
        XCTAssertFalse(verify([kAXDescriptionAttribute: "Stop Skydive" as NSString, kAXHelpAttribute: english]))
        for key in [kAXHelpAttribute, kAXTitleAttribute, "AXLabel"] {
            for other in ["Send", "Stop Skydive", "Mute microphone", "Expand voice controls"] {
                XCTAssertFalse(verify([kAXDescriptionAttribute: english, key: other as NSString]))
            }
        }
    }

    func testDirectVoiceDeliveryContinuesWhileTargetInputRemainsActive() async throws {
        for (mode, input): (SkydiveFocusedReturn.Mode, CoreAudioInputActivity) in [
            (.connecting, .targetOnly), (.speaking, .systemCaptureBusy)
        ] {
            let editor = TestCommandEditor()
            editor.hasVoiceControls = true
            editor.sendEnabled = false
            let scope = SkydiveReceiptObservation()
            scope.beginVoicePreparation()
            XCTAssertTrue(scope.observeVoiceCapture())
            try scope.authorizeVoiceDelivery()
            let text = "整理 Notes 11:40 🐬"
            var checks = 0
            let receipt = try await SkydiveCommandDelivery.send(
                text, to: editor, directOnly: true, allowFocusedReturn: true
            ) {
                checks += 1
                try RealSkydiveBridge.checkNewVoiceInput(input, mode: mode, authorized: scope.canPrepareVoice)
            }
            XCTAssertGreaterThanOrEqual(checks, 4)
            XCTAssertTrue(receipt.confirmed)
            XCTAssertEqual(receipt.submissionMethod, .targetedReturn)
            XCTAssertEqual(editor.writes, [.axSelectedText])
            XCTAssertEqual(editor.value, text)
            XCTAssertEqual(editor.returns, 1)
            XCTAssertEqual(editor.attempts, 1)
        }
    }

    func testNewVoiceRejectsACompetingRecorderImmediatelyBeforeReturn() async {
        for input: CoreAudioInputActivity in [.busy, .unavailable] {
            let editor = TestCommandEditor()
            editor.hasVoiceControls = true
            editor.sendEnabled = false
            let text = "只写一次"
            var checks = 0
            do {
                _ = try await SkydiveCommandDelivery.send(
                    text, to: editor, directOnly: true, allowFocusedReturn: true
                ) {
                    checks += 1
                    try RealSkydiveBridge.checkNewVoiceInput(
                        checks < 4 ? .targetOnly : input, mode: .speaking, authorized: true
                    )
                }
                XCTFail("Another recorder must prevent Return")
            } catch {
                XCTAssertTrue(error is SkydiveBridgeError)
            }
            XCTAssertEqual(editor.writes, [.axSelectedText])
            XCTAssertEqual(editor.value, text)
            XCTAssertEqual(editor.attempts, 0)
        }
    }

    func testVoiceTranscriptionCannotReplaceClearOrResubmitOurWrite() async {
        for text in ["", "口述改变了原句", "原指令 "] {
            let editor = TestCommandEditor()
            editor.hasVoiceControls = true
            editor.sendEnabled = false
            editor.afterWrite = { _ in text }
            do {
                _ = try await SkydiveCommandDelivery.send(
                    "原指令", to: editor, timeout: .milliseconds(180),
                    directOnly: true, allowFocusedReturn: true
                ) {}
                XCTFail("Changed or consumed text must never receive Return")
            } catch {
                XCTAssertTrue(error is SkydiveBridgeError)
            }
            XCTAssertEqual(editor.writes, [.axSelectedText])
            XCTAssertEqual(editor.value, text)
            XCTAssertEqual(editor.attempts, 0)
        }
    }

    func testJoiningVoiceCanRepeatOnlyThePreflightAndNeverRewriteAfterAnEmptyReadback() async throws {
        let scope = SkydiveReceiptObservation()
        XCTAssertTrue(scope.beginIdleVoicePreparation())
        let deadline = try XCTUnwrap(scope.preparationDeadline)
        try await SkydiveReceiptObservation.$current.withValue(scope) {
            let editor = TestCommandEditor()
            editor.claimWrite = {
                try scope.authorizeVoiceDelivery()
                guard scope.beginWriteAttempt() else { throw CancellationError() }
            }
            var checks = 0
            do {
                _ = try await SkydiveCommandDelivery.send("一次", to: editor, directOnly: true) {
                    checks += 1
                    if checks == 2 { throw SkydiveIdleBar.Wait.preflight }
                }
                XCTFail("An incomplete preflight must not write")
            } catch SkydiveIdleBar.Wait.preflight {}
            XCTAssertTrue(editor.writes.isEmpty)
            XCTAssertFalse(scope.hasAttemptedWrite)
            XCTAssertTrue(scope.failedBeforeWrite)
            XCTAssertEqual(scope.preparationDeadline, deadline)

            // A setter may have succeeded even if the next read returns empty.
            editor.afterWrite = { _ in "" }
            await assertRefusesDelivery("一次", editor: editor)
            XCTAssertTrue(scope.hasAttemptedWrite)
            XCTAssertFalse(scope.failedBeforeWrite)
            XCTAssertEqual(editor.writes, [.axSelectedText])
            editor.afterWrite = { $0 }
            await assertRefusesDelivery("一次", editor: editor)
            XCTAssertEqual(editor.writes, [.axSelectedText])
            XCTAssertEqual(editor.value, "")
            XCTAssertEqual(editor.attempts, 0)
        }
    }

    func testUnconfirmedSubmissionRejectsASecondDeliveryEvenIfTheFieldBecomesEmpty() async throws {
        let scope = SkydiveReceiptObservation()
        try await SkydiveReceiptObservation.$current.withValue(scope) {
            let editor = TestCommandEditor()
            editor.consumed = false
            let receipt = try await SkydiveCommandDelivery.send("一次", to: editor, timeout: .zero) {}
            XCTAssertFalse(receipt.confirmed)
            XCTAssertTrue(scope.hasAttemptedWrite)
            editor.value = ""
            do {
                _ = try await SkydiveCommandDelivery.send("一次", to: editor, timeout: .zero) {}
                XCTFail("An unconfirmed submission must not be retried")
            } catch is CancellationError {}
            XCTAssertEqual(editor.writes, [.axSelectedText])
            XCTAssertEqual(editor.attempts, 1)
        }
    }

    func testAnUncertainWriteCannotOfferManualCommandRecovery() async {
        let scope = SkydiveReceiptObservation()
        XCTAssertTrue(scope.failedBeforeWrite)
        await SkydiveReceiptObservation.$current.withValue(scope) {
            let editor = TestCommandEditor()
            editor.supportedMethod = .targetedUnicode
            do {
                _ = try await SkydiveCommandDelivery.send(
                    "不要重复", to: editor, directOnly: true
                ) {}
                XCTFail("Direct-only delivery must not synthesize text")
            } catch {
                XCTAssertTrue(error is SkydiveBridgeError)
            }
            XCTAssertFalse(scope.failedBeforeWrite)
            XCTAssertEqual(editor.writes, [.axSelectedText, .axValue])
            XCTAssertEqual(editor.attempts, 0)
        }
    }

    func testVoiceExpansionRecoversOnlyToAStableVerifiedPairDuringMount() {
        var gate = SkydiveExpansionGate()
        var report = singleVoicePanel()
        report.launcherFrameCount = 2
        report.matchingWindowCount = 2
        report.workingLayerCount = 1
        report.backdropVerified = true
        report.expandButtonCount = 2
        report.pairedVoiceExpand = false
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .zero))
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(250)))
        report.pairedVoiceExpand = true
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .milliseconds(300)))
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(479)))
        XCTAssertTrue(gate.observe(report, sameButton: true, elapsed: .milliseconds(480), ordinaryWaitComplete: false))
        gate.requested = true
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .seconds(1)))
    }

    func testVoiceExpansionRetainsTheOrdinaryWaitAndNeverExpandsOverAnEditor() {
        var gate = SkydiveExpansionGate()
        var report = singleVoicePanel()
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .zero))
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .seconds(1), ordinaryWaitComplete: false))
        report.textAreaCount = 1
        report.status = .editorChanged
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .milliseconds(1_100)))
        report.status = .noEditor
        report.textAreaCount = 0
        report.expandButtonCount = 2
        report.pairedVoiceExpand = true
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .milliseconds(1_350)))
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(1_570)))
    }

    func testVoicePreparationBlocksAnInputClaimImmediatelyBeforeTheWrite() async {
        let editor = TestCommandEditor()
        var checks = 0
        await assertRefusesDelivery("保持原稿", editor: editor) {
            checks += 1
            if checks == 2 { throw SkydiveBridgeError.injectionFailed("麦克风占用") }
        }
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(editor.writes, [])
        XCTAssertEqual(editor.value, "")
    }

    func testVoiceFirstReopenWaitsForLatePanelWithoutSendingAnotherToggle() throws {
        var wait = SkydiveLauncherWait(reopenedPID: 123, timeoutMs: 1_500)
        let hidden = SkydiveWindowLayerSnapshot()
        let panel = SkydiveWindowLayerSnapshot(hasOnscreenLauncherLayer: true)
        XCTAssertEqual(try wait.step(pid: 123, windows: hidden, microphone: .targetOnly, elapsed: .milliseconds(490)), .waiting)
        XCTAssertEqual(try wait.step(pid: 123, windows: hidden, microphone: .targetOnly, elapsed: .milliseconds(510)), .waiting)
        // A temporary gap in mic use must not re-enable a second toggle.
        XCTAssertEqual(try wait.step(pid: 123, windows: hidden, microphone: .idle, elapsed: .milliseconds(900)), .waiting)
        XCTAssertEqual(try wait.step(pid: 123, windows: panel, microphone: .targetOnly, elapsed: .milliseconds(1_200)), .ready(123))
    }

    func testReopenTimeoutAndBusyChecksCannotFallThroughToToggle() throws {
        let hidden = SkydiveWindowLayerSnapshot()
        let panel = SkydiveWindowLayerSnapshot(hasOnscreenLauncherLayer: true)
        let active = SkydiveWindowLayerSnapshot(hasOnscreenLauncherLayer: true, hasOnscreenWorkingLayer: true)
        var wait = SkydiveLauncherWait(reopenedPID: 123, timeoutMs: 1_500)
        XCTAssertEqual(try wait.step(pid: 123, windows: hidden, microphone: .targetOnly, elapsed: .milliseconds(500)), .waiting)
        for mic: CoreAudioInputActivity in [.busy, .unavailable] {
            XCTAssertThrowsError(try wait.step(pid: 123, windows: panel, microphone: mic, elapsed: .milliseconds(600)))
        }
        XCTAssertThrowsError(try wait.step(pid: 456, windows: panel, microphone: .idle, elapsed: .milliseconds(650)))
        XCTAssertThrowsError(try wait.step(pid: 123, windows: active, microphone: .targetOnly, elapsed: .milliseconds(900)))
        XCTAssertThrowsError(try wait.step(pid: 123, windows: hidden, microphone: .targetOnly, elapsed: .milliseconds(1_500))) {
            XCTAssertEqual($0 as? SkydiveBridgeError, .wakeTimedOut)
        }
    }

    func testOnlyUnansweredReopenCanRequestShortcut() throws {
        let hidden = SkydiveWindowLayerSnapshot()
        var reopen = SkydiveLauncherWait(reopenedPID: 123, timeoutMs: 1_500)
        var shortcut = SkydiveLauncherWait(reopenedPID: nil, timeoutMs: 1_500)
        XCTAssertEqual(try reopen.step(pid: 123, windows: hidden, microphone: .idle, elapsed: .milliseconds(500)), .tryShortcut)
        XCTAssertEqual(try shortcut.step(pid: 123, windows: hidden, microphone: .idle, elapsed: .milliseconds(500)), .waiting)
        XCTAssertThrowsError(try shortcut.step(pid: 123, windows: hidden, microphone: .idle, elapsed: .milliseconds(1_500)))
    }

    func testDirectOnlyReopenWaitsForLatePanelWithoutGlobalShortcut() throws {
        var wait = SkydiveLauncherWait(reopenedPID: 123, timeoutMs: 1_500, allowShortcut: false)
        XCTAssertEqual(try wait.step(
            pid: 123, windows: .init(), microphone: .idle, elapsed: .milliseconds(900)
        ), .waiting)
        XCTAssertEqual(try wait.step(
            pid: 123, windows: .init(hasOnscreenLauncherLayer: true), microphone: .idle, elapsed: .milliseconds(1_300)
        ), .ready(123))
    }

    func testDelayedDualPanelEditorDoesNotExpandEvenWhenAXSeesOnlyOneButton() {
        var report = singleVoicePanel()
        var gate = SkydiveExpansionGate()
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .zero))
        report.launcherFrameCount = 2
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(190)))
        report.matchingWindowCount = 2
        report.expandButtonCount = 2
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(610)))
        XCTAssertFalse(gate.observe(singleVoicePanel(), sameButton: true, elapsed: .milliseconds(820)))
        report.status = .ready
        report.textAreaCount = 1
        report.usableTextAreaCount = 1
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .milliseconds(950)))
        XCTAssertTrue(gate.sawEditor)
        XCTAssertTrue(gate.ambiguous)
        XCTAssertFalse(gate.requested)
    }

    func testExpansionAcceptsAStableDualPanelWithOneVerifiedControlAndOptionalBackdrop() {
        for backdrop in [false, true] {
            var gate = SkydiveExpansionGate()
            var report = singleVoicePanel()
            report.launcherFrameCount = 2
            report.matchingWindowCount = 2
            report.workingLayerCount = backdrop ? 1 : 0
            report.backdropVerified = backdrop
            XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .milliseconds(180)))
            XCTAssertTrue(gate.observe(report, sameButton: true, elapsed: .milliseconds(500)))
            gate.requested = true
            XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(1_500)))
        }
    }

    func testAnimationFromThreeToTwoPanelsRequiresNewStableObservation() {
        var gate = SkydiveExpansionGate()
        var report = singleVoicePanel()
        report.launcherFrameCount = 3
        report.matchingWindowCount = 3
        report.launcherWindowsVerified = false
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .zero))
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(200)))
        report.launcherFrameCount = 2
        report.matchingWindowCount = 2
        report.launcherWindowsVerified = true
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .milliseconds(400)))
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(490)))
        XCTAssertTrue(gate.observe(report, sameButton: true, elapsed: .milliseconds(600)))
    }

    func testExpansionRefusesUnverifiedWindowsAndUnrelatedWorkLayers() {
        let invalidations: [(inout SkydiveEditorDiagnostics) -> Void] = [
            { $0.launcherWindowsVerified = false }, { $0.status = .incompleteTree },
            { $0.workingLayerCount = 1 }, { $0.workingLayerCount = 2; $0.backdropVerified = true },
            { $0.status = .mountingBackdrop }, { $0.status = .editorChanged }
        ]
        for invalidate in invalidations {
            var gate = SkydiveExpansionGate()
            var report = singleVoicePanel()
            invalidate(&report)
            XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .zero))
            XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(1_500)))
        }
    }

    func testVoiceExpansionRequiresConsistentLabelsAndProtectsExistingLiveControls() {
        XCTAssertTrue(SkydiveAccessibilityHelper.hasOnlyExpandLabels(["Expand voice input", "", "展开语音输入"]))
        XCTAssertFalse(SkydiveAccessibilityHelper.hasOnlyExpandLabels([]))
        XCTAssertFalse(SkydiveAccessibilityHelper.hasOnlyExpandLabels(["Expand voice input", "Stop Skydive"]))
        XCTAssertFalse(SkydiveAccessibilityHelper.hasOnlyExpandLabels(["Expand"]))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Mute microphone"))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("STOP SKYDIVE"))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Stop Skydive later"))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesVoiceActiveLabel("Expand voice input"))
    }

    func testVoiceExpansionRequiresOneStableButtonAndCanOnlyBeRequestedOnce() {
        var gate = SkydiveExpansionGate()
        let report = singleVoicePanel()
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .zero))
        XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .milliseconds(170)))
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(190)))
        XCTAssertTrue(gate.observe(report, sameButton: true, elapsed: .milliseconds(350)))
        gate.requested = true
        XCTAssertFalse(gate.observe(report, sameButton: true, elapsed: .milliseconds(1_150)))
    }

    func testNeverExpandAfterAnUnreadableEditorOrMultipleButtons() {
        for count in [1, 2] {
            var gate = SkydiveExpansionGate()
            var report = singleVoicePanel()
            report.expandButtonCount = count
            if count == 1 {
                report.textAreaCount = 1
                report.status = .editorChanged
            }
            XCTAssertFalse(gate.observe(report, sameButton: false, elapsed: .zero))
            XCTAssertFalse(gate.observe(singleVoicePanel(), sameButton: true, elapsed: .milliseconds(200)))
            XCTAssertFalse(gate.observe(singleVoicePanel(), sameButton: true, elapsed: .milliseconds(990)))
        }
    }

    private func singleVoicePanel() -> SkydiveEditorDiagnostics {
        var report = SkydiveEditorDiagnostics()
        report.status = .noEditor
        report.hasLauncherLayer = true
        report.launcherWindowsVerified = true
        report.launcherFrameCount = 1
        report.matchingWindowCount = 1
        report.expandButtonCount = 1
        return report
    }

    func testVoiceWindowGeometryAcrossResizeAndSecondaryDisplay() {
        let initial = CGRect(x: -115, y: 5, width: 509, height: 116)
        let companion = CGRect(x: 0, y: 0, width: 338, height: 169)
        let mounted = CGRect(x: -115, y: 5, width: 509, height: 184)
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesLauncherFrame(initial, candidates: [companion, initial]))
        XCTAssertFalse(SkydiveAccessibilityHelper.matchesLauncherFrame(initial, candidates: [companion, mounted]))
        XCTAssertTrue(SkydiveAccessibilityHelper.matchesLauncherFrame(mounted, candidates: [companion, mounted]))
        XCTAssertTrue(SkydiveAccessibilityHelper.isUsableTextAreaSize(CGSize(width: 158, height: 20)))
        XCTAssertTrue(SkydiveAccessibilityHelper.isUsableTextAreaSize(CGSize(width: 188, height: 20)))
    }

    func testOnlyUniquelyMatchedHiddenVoiceOverlaysAreEligible() {
        typealias Window = SkydiveStateMonitor.WorkingWindow
        let cursor = CGRect(x: -22, y: 23, width: 28, height: 40)
        let drawing = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let overlays = [Window(id: 1, layer: 105, frame: cursor), Window(id: 2, layer: 106, frame: drawing)]
        let count = SkydiveAccessibilityHelper.verifiedHiddenCount
        XCTAssertEqual(count(overlays, [(cursor, true), (drawing, true)]), 2)
        XCTAssertEqual(count(overlays, [(cursor, false), (drawing, true)]), 1)
        XCTAssertEqual(count(overlays, [(cursor, nil), (drawing, true)]), 1)
        XCTAssertEqual(count(overlays, [(drawing, true)]), 1)
        XCTAssertEqual(count(overlays, [(cursor, true), (cursor, true), (drawing, true)]), 1)
        XCTAssertEqual(count([overlays[0], overlays[0]], [(cursor, true)]), 1)
        XCTAssertEqual(count([Window(id: 3, layer: 102, frame: drawing)], [(drawing, true)]), 0)
    }

    func testHiddenVoiceHandoffAppliesOnlyToOwnWakeWithLauncherAndNoOutput() throws {
        func permitted(wake: Bool = true, launcher: Bool = true, hidden: Int = 2, output: Bool = false) -> Bool {
            SkydiveAccessibilityHelper.permitsVoiceHandoff(
                didWake: wake, hasLauncher: launcher, workingCount: 2, hiddenCount: hidden, hasOutput: output
            )
        }
        XCTAssertTrue(permitted())
        XCTAssertFalse(permitted(wake: false))
        XCTAssertFalse(permitted(launcher: false))
        XCTAssertFalse(permitted(hidden: 1))
        XCTAssertFalse(permitted(output: true))
        let windows = SkydiveWindowLayerSnapshot(hasOnscreenLauncherLayer: true, hasOnscreenWorkingLayer: true)
        var wait = SkydiveLauncherWait(reopenedPID: 123, timeoutMs: 1_500)
        XCTAssertEqual(try wait.step(
            pid: 123, windows: windows, microphone: .targetOnly, elapsed: .milliseconds(590), overlay: .hiddenVoice
        ), .ready(123))
        XCTAssertThrowsError(try wait.step(
            pid: 123, windows: windows, microphone: .busy, elapsed: .milliseconds(610), overlay: .hiddenVoice
        ))
        XCTAssertThrowsError(try wait.step(
            pid: 123, windows: .init(hasOnscreenWorkingLayer: true), microphone: .idle,
            elapsed: .milliseconds(620), overlay: .hiddenVoice
        ))
    }

    func testClosingLauncherOverExistingHiddenLayersDoesNotConfirmSubmission() {
        typealias Window = SkydiveStateMonitor.WorkingWindow
        let frame = CGRect(x: 54, y: 91, width: 28, height: 40)
        let before: Set<CGWindowID> = [8, 9]
        let old = Window(id: 8, layer: 105, frame: frame)
        let fresh = Window(id: 12, layer: 105, frame: frame)
        let confirms = SkydiveAccessibilityHelper.hasNewWorkingOverlay
        XCTAssertFalse(confirms([old], before, [(frame, true)]))
        XCTAssertFalse(confirms([old], before, [(frame, false)]))
        XCTAssertFalse(confirms([fresh], before, [(frame, true)]))
        XCTAssertFalse(confirms([fresh], before, [(frame, nil)]))
        XCTAssertFalse(confirms([Window(id: 15, layer: 102, frame: frame)], before, [(frame, false)]))
        XCTAssertFalse(confirms([fresh], before, []))
        XCTAssertFalse(confirms([fresh], before, [(frame, false), (frame, true)]))
        XCTAssertFalse(confirms([fresh], [kCGNullWindowID], [(frame, false)]))
        XCTAssertTrue(confirms([fresh], before, [(frame, false)]))
    }
}

// MARK: - Backdrop accompanying a newly opened voice launcher

extension SkydiveBridgeTests {
    private func backdropReport() -> SkydiveEditorDiagnostics {
        var report = SkydiveEditorDiagnostics()
        report.hasLauncherLayer = true
        report.workingLayerCount = 1
        report.backdropLayerCount = 1
        report.backdropCoversDisplay = true
        report.backdropIsDialog = true
        report.backdropFocused = false
        report.backdropChildCount = 0
        report.backdropVerified = true
        report.targetHasOutput = false
        return report
    }

    func testVoiceTransitionBlocksWorkDuringWindowAnimationBeforeWaitingForAnEditor() throws {
        // A CG/AX mismatch during the transition must not hide positive
        // evidence of another task, even if that task goes away on the next poll.
        func check(_ layers: [Int], _ report: SkydiveEditorDiagnostics, unsafe: Bool = false) throws {
            let windows = layers.enumerated().map { index, layer in
                SkydiveStateMonitor.WorkingWindow(
                    id: CGWindowID(index + 1), layer: layer, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117)
                )
            }
            let visible = SkydiveStateMonitor.VisibleWindows(
                snapshot: .init(hasOnscreenWorkingLayer: !windows.isEmpty), launcherFrames: [], working: windows
            )
            try SkydiveVoiceTransition.checkActivity(visible: visible, report: report, unsafeVoiceControls: unsafe)
        }
        let empty = backdropReport()
        XCTAssertNoThrow(try check([102], empty))
        var mounting = empty
        mounting.backdropIsDialog = nil
        mounting.backdropChildCount = nil
        mounting.backdropVerified = false
        XCTAssertNoThrow(try check([102], mounting))
        XCTAssertFalse(mounting.hasSoleEmptyBackdrop)
        for layers in [[105], [106], [102, 102], [102, 105], [105, 106]] {
            XCTAssertThrowsError(try check(layers, empty)) {
                XCTAssertEqual($0 as? SkydiveBridgeError, SkydiveIdleBar.taskActive)
            }
        }
        XCTAssertThrowsError(try check([], .init(), unsafe: true)) {
            XCTAssertEqual($0 as? SkydiveBridgeError, SkydiveIdleBar.taskActive)
        }
        let active: [(inout SkydiveEditorDiagnostics) -> Void] = [
            { $0.backdropChildCount = 1 }, { $0.backdropFocused = true },
            { $0.backdropCoversDisplay = false }, { $0.backdropIsDialog = false }
        ]
        for mutate in active {
            var report = empty
            mutate(&report)
            XCTAssertThrowsError(try check([102], report)) {
                XCTAssertEqual($0 as? SkydiveBridgeError, SkydiveIdleBar.taskActive)
            }
        }
        var output = empty
        output.targetHasOutput = true
        XCTAssertThrowsError(try check([102], output)) {
            XCTAssertEqual($0 as? SkydiveBridgeError, SkydiveIdleBar.outputActive)
        }
    }

    func testVoicePreflightSeparatesUnknownAXStateFromProvenTakeovers() {
        for missing: SkydiveSubmissionBlock in [.inaccessibleFocus, .incompleteTree, .unreadableText] {
            XCTAssertNoThrow(try SkydiveVoiceTransition.reject(missing))
        }
        let conflicts: [(SkydiveSubmissionBlock, SkydiveBridgeError)] = [
            (.lostFocus, SkydiveIdleBar.userControl), (.wrongFocusedEditor, SkydiveIdleBar.userControl),
            (.wrongFocusedWindow, SkydiveIdleBar.otherWindow), (.wrongOwner, SkydiveIdleBar.otherWindow),
            (.wrongAncestor, SkydiveIdleBar.otherWindow), (.multipleEditors, .editorAmbiguous),
            (.otherWindowAction, SkydiveIdleBar.taskActive), (.activeSession, SkydiveIdleBar.taskActive),
            (.confirmAction, SkydiveIdleBar.taskActive), (.defaultButton, SkydiveIdleBar.taskActive),
            (.targetOutput, SkydiveIdleBar.outputActive), (.unknownAction, SkydiveIdleBar.unknownAction),
            (.unknownButton, SkydiveIdleBar.unknownButton), (.conflictingLabels, SkydiveIdleBar.controlConflict)
        ]
        for (block, expected) in conflicts {
            XCTAssertThrowsError(try SkydiveVoiceTransition.reject(block)) {
                XCTAssertEqual($0 as? SkydiveBridgeError, expected)
            }
        }
    }

    func testBackdropNeverChangesGlobalWorkingStateOrReusesAnExistingSession() {
        let report = backdropReport()
        let classify = SkydiveLauncherOverlay.classify
        XCTAssertEqual(classify(report, 4, false, false), .blocked)
        XCTAssertEqual(classify(report, 4, true, false), .blocked)
        XCTAssertEqual(classify(report, nil, true, true), .blocked)
        XCTAssertEqual(classify(report, kCGNullWindowID, true, true), .blocked)
        XCTAssertEqual(classify(report, 4, true, true), .backdrop(4))
        let layer = SkydiveStateFusion.classifyOnscreenWindow(
            layer: 102, alpha: 1, bounds: CGRect(x: 0, y: 0, width: 1728, height: 1117)
        )
        XCTAssertTrue(layer.isWorking)
        XCTAssertEqual(SkydiveStateFusion.resolve(.init(
            isInstalled: true, runningPID: 22,
            windows: .init(hasOnscreenLauncherLayer: true, hasOnscreenWorkingLayer: true)
        )), .working)
    }

    func testRejectsInteractivePartialFocusedAndMixedBackdrops() {
        let invalidations: [(inout SkydiveEditorDiagnostics) -> Void] = [
            { $0.backdropChildCount = 1 }, { $0.backdropFocused = true },
            { $0.backdropCoversDisplay = false }, { $0.backdropIsDialog = false },
            { $0.workingLayerCount = 2 }
        ]
        for invalidate in invalidations {
            var report = backdropReport()
            invalidate(&report)
            XCTAssertEqual(SkydiveLauncherOverlay.classify(
                report, backdropID: 4, didWake: true, fromClosed: true
            ), .blocked)
        }
    }

    func testPendingBackdropAndStartupSoundOnlyWaitUntilReady() {
        let classify = SkydiveLauncherOverlay.classify
        var report = backdropReport()
        report.hasLauncherLayer = false
        XCTAssertEqual(classify(report, 4, true, true), .mountingBackdrop(4))
        report.hasLauncherLayer = true
        report.backdropVerified = false
        report.backdropChildCount = nil
        XCTAssertEqual(classify(report, 4, true, true), .mountingBackdrop(4))
        report = backdropReport()
        report.targetHasOutput = true
        XCTAssertEqual(classify(report, 4, true, true), .mountingBackdrop(4))
        report.targetHasOutput = false
        XCTAssertEqual(classify(report, 4, true, true), .backdrop(4))
    }

    func testBackdropCanAppearBeforeEditorWithoutTriggeringShortcut() throws {
        var wait = SkydiveLauncherWait(reopenedPID: 123, timeoutMs: 1_500, closedPID: 123)
        let early = SkydiveWindowLayerSnapshot(hasOnscreenWorkingLayer: true)
        let ready = SkydiveWindowLayerSnapshot(hasOnscreenLauncherLayer: true, hasOnscreenWorkingLayer: true)
        XCTAssertEqual(try wait.step(
            pid: 123, windows: early, microphone: .idle, elapsed: .milliseconds(510), overlay: .mountingBackdrop(6)
        ), .waiting)
        XCTAssertTrue(wait.targetResponded)
        XCTAssertEqual(try wait.step(
            pid: 123, windows: ready, microphone: .targetOnly, elapsed: .milliseconds(930), overlay: .backdrop(6)
        ), .ready(123))
    }

    func testBackdropCannotBypassProcessReplacementMicOrTimeoutProtection() throws {
        let early = SkydiveWindowLayerSnapshot(hasOnscreenWorkingLayer: true)
        let visible = SkydiveWindowLayerSnapshot(hasOnscreenLauncherLayer: true, hasOnscreenWorkingLayer: true)
        var wait = SkydiveLauncherWait(reopenedPID: 123, timeoutMs: 1_500, closedPID: 123)
        _ = try wait.step(pid: 123, windows: early, microphone: .idle, elapsed: .zero, overlay: .mountingBackdrop(6))
        XCTAssertThrowsError(try wait.step(
            pid: 123, windows: visible, microphone: .busy, elapsed: .milliseconds(600), overlay: .backdrop(6)
        ))
        XCTAssertThrowsError(try wait.step(
            pid: 124, windows: visible, microphone: .idle, elapsed: .milliseconds(700), overlay: .backdrop(6)
        ))
        XCTAssertThrowsError(try wait.step(
            pid: 123, windows: visible, microphone: .idle, elapsed: .milliseconds(800), overlay: .backdrop(7)
        ))
        XCTAssertThrowsError(try wait.step(
            pid: 123, windows: early, microphone: .idle, elapsed: .milliseconds(1_500), overlay: .mountingBackdrop(6)
        )) { XCTAssertEqual($0 as? SkydiveBridgeError, .notClosed(current: .working)) }
        var replaced = SkydiveLauncherWait(reopenedPID: 124, timeoutMs: 1_500, closedPID: 123)
        XCTAssertThrowsError(try replaced.step(
            pid: 124, windows: visible, microphone: .idle, elapsed: .zero, overlay: .backdrop(6)
        ))
    }

    func testBackdropRequiresCompleteOneToOneWindowMatch() {
        let main = CGRect(x: -115, y: 5, width: 509, height: 116)
        let companion = CGRect(x: 0, y: 0, width: 338, height: 169)
        let matches = SkydiveAccessibilityHelper.hasUniqueLauncherWindows
        XCTAssertTrue(matches([main], [main]))
        XCTAssertTrue(matches([main, companion], [companion, main]))
        XCTAssertFalse(matches([main], [main, main, main]))
        XCTAssertFalse(matches([main, companion], [main]))
        XCTAssertFalse(matches([main, companion], [main, main]))
        XCTAssertFalse(matches([main, main], [main, companion]))
    }

    func testBackdropRequiresUniqueFocusedWritableOwnedEditor() {
        var report = backdropReport()
        report.launcherWindowsVerified = true
        report.textAreaCount = 1
        report.usableTextAreaCount = 1
        report.focused = true
        report.ownerMatches = true
        report.ancestorMatches = true
        report.selectedTextWritable = true
        XCTAssertTrue(report.hasVerifiedBackdropEditor)
        let invalidations: [(inout SkydiveEditorDiagnostics) -> Void] = [
            { $0.focused = nil }, { $0.focused = false }, { $0.ownerMatches = nil },
            { $0.ancestorMatches = false }, { $0.launcherWindowsVerified = false },
            { $0.textAreaCount = 2 }, { $0.selectedTextWritable = false }
        ]
        for invalidate in invalidations {
            var changed = report
            invalidate(&changed)
            XCTAssertFalse(changed.hasVerifiedBackdropEditor)
        }
        report.selectedTextWritable = false
        report.valueWritable = true
        XCTAssertTrue(report.hasVerifiedBackdropEditor)
    }
}
