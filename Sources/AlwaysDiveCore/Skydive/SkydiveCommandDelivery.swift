import Foundation

/// A single editor and its own send button, pinned for the entire transaction.
/// A false write result is reserved for a definitively unsupported input method.
protocol SkydiveCommandEditor {
    var value: String? { get }
    /// Read the same pinned field while the surrounding panel animates.
    /// This sample can start the stability clock, never authorize an action.
    var observedValue: String? { get }
    var claimsWriteAtSetter: Bool { get }
    var readRejection: SkydiveSubmissionBlock { get }
    var returnFocusBlock: SkydiveSubmissionBlock? { get }
    func write(_ text: String, via method: SkydiveDeliveryMethod, beforeSetting: () throws -> Void) async throws -> Bool
    func sendAction(returnState: SkydiveReturnState) throws -> Result<SkydiveSubmitAction, SkydiveSubmissionBlock>
    var didConsumeText: Bool { get }
}

extension SkydiveCommandEditor {
    var observedValue: String? { value }
    var claimsWriteAtSetter: Bool { false }
}

typealias SkydiveSubmitAction = (
    _ expected: String, _ recheck: () throws -> Void
) throws -> SkydiveSubmissionMethod?

enum SkydiveReturnState { case disabled, stabilizing, ready }

struct SkydiveReturnReadiness {
    private var stableSince: Duration?
    private var lostFocus: SkydiveSubmissionBlock?

    mutating func interruptLayout() { stableSince = nil }

    /// A failed read proves neither focus nor loss of focus. Wait for a new
    /// stable interval. An actual transfer of focus permanently vetoes typing.
    mutating func observe(
        _ block: SkydiveSubmissionBlock?, exact: Bool, elapsed: Duration
    ) -> SkydiveSubmissionBlock? {
        if let lostFocus { return lostFocus }
        if let block {
            stableSince = nil
            // Editing can synchronously move the first responder. Even the
            // first post-write observation may already prove a focus change.
            if block != .inaccessibleFocus { lostFocus = block }
            return block
        }
        guard exact else {
            stableSince = nil
            return .unreadableText
        }
        if stableSince == nil { stableSince = elapsed }
        return elapsed - (stableSince ?? elapsed) >= .milliseconds(120) ? nil : .unstableText
    }
}

struct SkydiveCommandDelivery {
    let method: SkydiveDeliveryMethod
    let submissionMethod: SkydiveSubmissionMethod?
    let confirmed: Bool

    /// Never retry after an accepted write or an attempted submit. Even if an AX
    /// call times out, the other process may have received the request.
    static func send(
        _ text: String,
        to editor: any SkydiveCommandEditor,
        timeout: Duration = .milliseconds(1_500),
        directOnly: Bool = false,
        allowFocusedReturn: Bool = false,
        observer: RealSkydiveBridge.DeliveryObserver? = nil,
        beforeAction: () throws -> Void
    ) async throws -> Self {
        observer?(.checkingWrite, nil)
        if !editor.claimsWriteAtSetter, let scope = SkydiveReceiptObservation.current,
           !scope.beginWriteAttempt() { throw CancellationError() }
        let method = try await write(text, to: editor, directOnly: directOnly, beforeAction: beforeAction)
        SkydiveReceiptObservation.current?.acceptedWrite()
        observer?(.written, nil)
        let submission: SkydiveSubmissionMethod
        do {
            // A layout change never extends the original voice authorization
            // or starts another write. This budget includes final AX reads.
            let limit = ContinuousClock.now + timeout
            let deadline = min(limit, SkydiveReceiptObservation.current?.preparationDeadline ?? limit)
            func recheck() throws {
                try beforeAction()
                if editor.claimsWriteAtSetter && ContinuousClock.now >= deadline {
                    throw SkydiveSubmissionBlock.unstableText
                }
            }
            let submit = try await waitForSendAction(
                in: editor, expected: text, deadline: deadline, observer: observer, recheck: recheck,
                restriction: !allowFocusedReturn ? .existingSession : (method == .targetedUnicode ? .compatibilityWrite : nil)
            )
            observer?(.checkingSubmit, nil)
            try recheck()
            // Both actions revalidate the entire pinned field and the fresh
            // control inventory immediately before dispatch.
            try Task.checkCancellation()
            guard let sent = try submit(text, recheck) else {
                return Self(method: method, submissionMethod: nil, confirmed: false)
            }
            submission = sent
        } catch let block as SkydiveSubmissionBlock {
            report(.submissionRejected, block: block, to: observer)
            throw SkydiveBridgeError.injectionFailed("已写入，\(block.detail)，未发送")
        } catch let error as SkydiveBridgeError {
            let block: SkydiveSubmissionBlock
            switch error {
            case .notClosed: block = .activeSession
            case .injectionFailed("其他应用正在使用麦克风，未发送"): block = .microphoneBusy
            case .injectionFailed("无法确认麦克风是否空闲，未发送"): block = .microphoneUnknown
            default: block = .targetChanged
            }
            report(.submissionRejected, block: block, to: observer)
            throw error
        }
        SkydiveReceiptObservation.current?.submitted(submission, method: method, byteCount: text.utf8.count)
        report(.submitted, method: submission, to: observer)

        let deadline = ContinuousClock.now.advanced(by: timeout)
        repeat {
            if editor.didConsumeText { return Self(method: method, submissionMethod: submission, confirmed: true) }
            if ContinuousClock.now >= deadline { break }
            try await SkydiveReceiptObservation.waitForNextRead()
        } while true
        return Self(method: method, submissionMethod: submission, confirmed: false)
    }

    private static func write(
        _ text: String,
        to editor: any SkydiveCommandEditor,
        directOnly: Bool,
        beforeAction: () throws -> Void
    ) async throws -> SkydiveDeliveryMethod {
        let methods: [SkydiveDeliveryMethod] = [.axSelectedText, .axValue, .targetedUnicode]
        for method in methods {
            if directOnly && method == .targetedUnicode { break }
            try Task.checkCancellation()
            try beforeAction()
            guard let draft = editor.observedValue else {
                throw SkydiveBridgeError.editorUnreadable
            }
            guard draft.isEmpty else {
                throw SkydiveBridgeError.injectionFailed("已保留 Skydive 草稿，未发送")
            }
            if try await editor.write(text, via: method, beforeSetting: beforeAction) { return method }
        }
        throw SkydiveBridgeError.editorNotWritable
    }

    private static func report(
        _ stage: SkydiveDeliveryStage, block: SkydiveSubmissionBlock? = nil,
        method: SkydiveSubmissionMethod? = nil, to observer: RealSkydiveBridge.DeliveryObserver?
    ) {
        guard let observer else { return }
        var result = SkydiveEditorDiagnostics()
        result.status = .ready
        result.submissionBlock = block
        result.submissionMethod = method
        observer(stage, result)
    }

    /// Poll only the original editor. A button and Return are mutually
    /// exclusive. No action is tried until the exact content is verified.
    private static func waitForSendAction(
        in editor: any SkydiveCommandEditor, expected: String, deadline: ContinuousClock.Instant,
        observer: RealSkydiveBridge.DeliveryObserver?, recheck: () throws -> Void,
        restriction: SkydiveSubmissionBlock?
    ) async throws -> SkydiveSubmitAction {
        let start = ContinuousClock.now
        var matched = false
        var readiness = SkydiveReturnReadiness()
        var lastBlock: SkydiveSubmissionBlock?
        repeat {
            try Task.checkCancellation()
            let poll = ContinuousClock.now
            if editor.claimsWriteAtSetter {
                guard poll < deadline else { break }
                try recheck()
            }
            let value = editor.observedValue
            let exact = value?.utf8.elementsEqual(expected.utf8) == true
            let keyBlock = restriction ?? readiness.observe(
                editor.returnFocusBlock, exact: exact, elapsed: start.duration(to: .now)
            )
            if editor.claimsWriteAtSetter {
                if let keyBlock, ![.unstableText, .unreadableText, .inaccessibleFocus].contains(keyBlock) {
                    throw keyBlock
                }
                if !exact, value != nil { throw SkydiveSubmissionBlock.changedText }
            }
            let block: SkydiveSubmissionBlock
            if exact {
                matched = true
                let mode: SkydiveReturnState = keyBlock == nil ? .ready
                    : (keyBlock == .unstableText ? .stabilizing : .disabled)
                switch try editor.sendAction(returnState: mode) {
                case .success(let action): return action
                case .failure(.ambiguousWindow) where editor.claimsWriteAtSetter:
                    // The editor has already ruled out a different main window,
                    // field, task or control. Restart the full stable interval.
                    readiness.interruptLayout()
                    block = .ambiguousWindow
                case .failure(.conflictingLabels): throw SkydiveSubmissionBlock.conflictingLabels
                case .failure(.sendAmbiguous): throw SkydiveSubmissionBlock.sendAmbiguous
                case .failure(let reason): block = reason == .sendMissing ? keyBlock ?? reason : reason
                }
            } else if let value, matched || !value.isEmpty {
                throw SkydiveSubmissionBlock.changedText
            } else {
                let reason = value == nil ? editor.readRejection : .unreadableText
                switch reason {
                case .unreadableText, .incompleteTree, .inaccessibleFocus:
                    if let keyBlock, restriction == nil, keyBlock != .unreadableText {
                        block = keyBlock
                    } else {
                        block = reason
                    }
                default: throw reason
                }
            }
            if block != lastBlock {
                report(.assessingSubmission, block: block, to: observer)
                lastBlock = block
            }
            if ContinuousClock.now >= deadline { break }
            // A cross-process AX read can already exceed one polling period.
            try await Task.sleep(until: min(poll + .milliseconds(20), deadline), clock: .continuous)
        } while true
        throw lastBlock ?? SkydiveSubmissionBlock.unreadableText
    }
}
