import XCTest
@testable import AlwaysDiveApp

final class AppLaunchOptionsTests: XCTestCase {
    func testPausedUpdateDoesNotChangeNextLaunch() {
        let update = AppLaunchOptions.parse(arguments: ["AlwaysDive", "--background", "--start-paused"])
        XCTAssertFalse(update.shouldOpenSettingsOnLaunch)
        XCTAssertFalse(update.shouldStartListening(autoStart: true))
        XCTAssertFalse(update.shouldStartListening(autoStart: false))

        let normal = AppLaunchOptions.parse(arguments: ["AlwaysDive"])
        XCTAssertTrue(normal.shouldOpenSettingsOnLaunch)
        XCTAssertTrue(normal.shouldStartListening(autoStart: true))
        XCTAssertFalse(normal.shouldStartListening(autoStart: false))
    }

    func testBackgroundAndListeningAreIndependent() {
        let background = AppLaunchOptions.parse(arguments: ["AlwaysDive", "--background"])
        XCTAssertFalse(background.shouldOpenSettingsOnLaunch)
        XCTAssertTrue(background.shouldStartListening(autoStart: true))
        XCTAssertFalse(background.shouldStartListening(autoStart: false))

        let settings = AppLaunchOptions.parse(arguments: ["AlwaysDive", "--start-paused", "--open-settings"])
        XCTAssertTrue(settings.shouldOpenSettingsOnLaunch)
        XCTAssertFalse(settings.shouldStartListening(autoStart: true))
    }
}
