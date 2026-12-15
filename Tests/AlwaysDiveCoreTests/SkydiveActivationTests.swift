import XCTest
@testable import AlwaysDiveCore

final class SkydiveActivationTests: XCTestCase {
    func testForegroundRequiresProcessAndSystemFocusTogether() {
        let target: Int32 = 42
        let candidates: [Int32?] = [nil, target, 73]
        for frontmost in candidates {
            for systemFocused in candidates {
                for active in [true, false] {
                    let expected = frontmost == target && active && systemFocused == target
                    XCTAssertEqual(
                        SkydiveActivation.focused(
                            pid: target, frontmost: frontmost, active: active,
                            systemFocused: systemFocused, canPost: true
                        ),
                        expected
                    )
                }
            }
        }
    }

    func testActivationCannotSubstituteForPostingPermissionOrValidPID() {
        XCTAssertFalse(SkydiveActivation.focused(
            pid: 42, frontmost: 42, active: true, systemFocused: 42, canPost: false
        ))
        for pid: Int32 in [0, -1] {
            XCTAssertFalse(SkydiveActivation.focused(
                pid: pid, frontmost: pid, active: true, systemFocused: pid, canPost: true
            ))
        }
    }

    func testRestoreOnlyThePreviousApplicationAfterOurOwnActivation() {
        XCTAssertTrue(restore())
        XCTAssertFalse(restore(requested: false))
        XCTAssertFalse(restore(previousTerminated: true))
        XCTAssertFalse(restore(previous: 42))
        XCTAssertFalse(restore(previous: 0))
        XCTAssertFalse(restore(previous: -1))
        XCTAssertFalse(restore(pid: 0))
        XCTAssertFalse(restore(pid: -1))
    }

    func testRestoreYieldsToUserOrWindowChangeEvenIfTargetStaysActive() {
        XCTAssertFalse(restore(userIntervened: true))
        XCTAssertFalse(restore(samePanel: false))
        XCTAssertFalse(restore(stillFocused: false))
    }

    private func restore(
        pid: Int32 = 42, previous: Int32 = 73, previousTerminated: Bool = false,
        requested: Bool = true, stillFocused: Bool = true, userIntervened: Bool = false,
        samePanel: Bool = true
    ) -> Bool {
        SkydiveActivation.canRestore(
            pid: pid, previous: previous, previousTerminated: previousTerminated, requested: requested,
            stillFocused: stillFocused, userIntervened: userIntervened, samePanel: samePanel
        )
    }
}
