import Foundation
import XCTest
@testable import AlwaysDiveCore

final class SkydiveTextPreferenceTests: XCTestCase {
    private typealias Preference = SkydiveTextPreference

    private final class Store: Preference.Store {
        var isManaged = false
        var local: Preference.Value
        var effective: Preference.Value
        var persist = true
        var synchronizeFailure: Int?
        var writes = 0
        var flushes = 0

        init(_ value: Preference.Value) {
            local = value
            effective = value
        }

        func synchronize() -> Bool {
            flushes += 1
            return synchronizeFailure != flushes
        }

        func set(_ target: Preference.Target) {
            writes += 1
            if persist {
                local = target.value
                effective = target.value
            }
        }
    }

    func testMissingPreferenceRequiresAnObservedVersionAndBuildPair() {
        XCTAssertTrue(Preference.knownSchema(version: "26.1213.1002518", build: "1002518"))
        XCTAssertTrue(Preference.knownSchema(version: "26.1214.1002552", build: "1002552"))
        XCTAssertFalse(Preference.knownSchema(version: "26.1213.1002518", build: "1002552"))
        XCTAssertFalse(Preference.knownSchema(version: "26.1214.1002552", build: "1002518"))
        XCTAssertFalse(Preference.knownSchema(version: "26.1215.1002553", build: "1002553"))
    }

    func testOnlyAnEnabledOfficialNewLaunchCanChooseInputMode() {
        let real = SkydiveBridgeConfig(targetMode: .real)
        XCTAssertNil(Preference.eligibility(config: real, state: .closed, pid: 42))
        XCTAssertNil(Preference.eligibility(config: real, state: .notRunning, pid: nil))
        for state: SkydiveState in [.visible, .working, .notInstalled, .notRunning] {
            XCTAssertEqual(Preference.eligibility(config: real, state: state, pid: 42), .ineligible)
        }
        for pid: pid_t? in [nil, 0, -1] {
            XCTAssertEqual(Preference.eligibility(config: real, state: .closed, pid: pid), .ineligible)
        }
        for config in [
            SkydiveBridgeConfig(targetMode: .mock),
            SkydiveBridgeConfig(targetMode: .mock, bundleIdentifier: SkydiveStateMonitor.realBundleIdentifier),
            SkydiveBridgeConfig(targetMode: .real, bundleIdentifier: "com.example.skydive")
        ] {
            XCTAssertEqual(Preference.eligibility(config: config, state: .closed, pid: 42), .ineligible)
            XCTAssertEqual(Preference.eligibility(config: config, state: .notRunning, pid: nil), .ineligible)
        }
        let disabled = SkydiveBridgeConfig(autoSwitchFromVoiceMode: false)
        XCTAssertEqual(Preference.eligibility(config: disabled, state: .closed, pid: 42), .disabled)
        let noColdStart = SkydiveBridgeConfig(allowReopenFallback: false)
        XCTAssertEqual(Preference.eligibility(config: noColdStart, state: .notRunning, pid: nil), .ineligible)
        XCTAssertFalse(Preference.verifiedColdInstall(URL(fileURLWithPath: "/tmp/Skydive.app")))
    }

    func testVoiceWithEditorRequiresAnExplicitChoiceAndEnabledAutomaticSwitching() {
        var config = SkydiveBridgeConfig(targetMode: .real)
        XCTAssertEqual(Preference.Target(config: config), .text)
        config.voiceWithEditor = false
        XCTAssertEqual(Preference.Target(config: config), .text)
        config.voiceWithEditor = true
        XCTAssertEqual(Preference.Target(config: config), .voiceWithEditor)
        XCTAssertNil(Preference.eligibility(config: config, state: .closed, pid: 42))
        XCTAssertEqual(Preference.eligibility(config: config, state: .visible, pid: 42), .ineligible)
        config.autoSwitchFromVoiceMode = false
        XCTAssertEqual(Preference.eligibility(config: config, state: .closed, pid: 42), .disabled)
        XCTAssertEqual(Preference.eligibility(config: config, state: .notRunning, pid: nil), .disabled)
    }

    func testVoiceWithEditorReplacesTextOrFoldedVoiceOnceAndVerifiesBothReads() {
        for mode: Preference.Value in [.text, .voice, .missing] {
            let store = Store(mode)
            var checked = 0
            XCTAssertEqual(Preference.ensure(.voiceWithEditor, in: store, knownSchema: mode == .missing) {
                checked += 1
            }, .updated)
            XCTAssertEqual(store.local, .voiceWithEditor)
            XCTAssertEqual(store.effective, .voiceWithEditor)
            XCTAssertEqual(Preference.ensure(.voiceWithEditor, in: store, knownSchema: false) {
                XCTFail()
            }, .alreadyVoiceWithEditor)
            XCTAssertEqual(checked, 1)
            XCTAssertEqual(store.writes, 1)
        }
    }

    func testVoiceWithEditorPreservesManagedUnknownAndConcurrentPreferences() {
        for mode: Preference.Value in [.unknown, .missing] {
            let store = Store(mode)
            XCTAssertEqual(Preference.ensure(.voiceWithEditor, in: store, knownSchema: false) { XCTFail() }, .unsupported)
            XCTAssertEqual(store.writes, 0)
        }
        let store = Store(.text)
        store.isManaged = true
        XCTAssertEqual(Preference.ensure(.voiceWithEditor, in: store, knownSchema: true) { XCTFail() }, .managed)
        store.isManaged = false
        XCTAssertEqual(Preference.ensure(.voiceWithEditor, in: store, knownSchema: true) {
            store.local = .voice
            store.effective = .voice
        }, .changed)
        XCTAssertEqual(store.writes, 0)
        store.persist = false
        XCTAssertEqual(Preference.ensure(.voiceWithEditor, in: store, knownSchema: true) {}, .readbackFailed)
        XCTAssertEqual(store.writes, 1)
    }

    func testReadbackAndRepeatLaunchOnlyWriteARecognizedVoiceValueOnce() {
        for mode: Preference.Value in [.voice, .voiceWithEditor] {
            let store = Store(mode)
            var checked = 0
            XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: false) { checked += 1 }, .updated)
            XCTAssertEqual(store.effective, .text)
            XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: false) { checked += 1 }, .alreadyText)
            XCTAssertEqual(checked, 1)
            XCTAssertEqual(store.writes, 1)
        }
    }

    func testUnrecognizedValuesAndMissingKeysOnUnknownBuildsRemainUntouched() {
        for value: Any in ["VOICE", "future", "", true, 1, ["voice"], NSNull()] {
            let store = Store(Preference.Value(value))
            XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: true) { XCTFail() }, .unsupported)
            XCTAssertEqual(store.writes, 0)
        }
        let store = Store(Preference.Value(nil))
        XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: false) { XCTFail() }, .unsupported)
        XCTAssertEqual(store.writes, 0)
        XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: true) {}, .updated)
        XCTAssertEqual(store.writes, 1)
    }

    func testNoWriteForManagedOverridesOrChangedEffectiveDomain() {
        let store = Store(.voice)
        store.isManaged = true
        XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: true) { XCTFail() }, .managed)
        store.effective = .text
        XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: true) { XCTFail() }, .alreadyText)
        store.isManaged = false
        store.effective = .voiceWithEditor
        XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: true) { XCTFail() }, .unsupported)
        XCTAssertEqual(store.writes, 0)
    }

    func testBeforeWriteRechecksIdentityAndDoesNotOverwriteAnInterveningChoice() {
        let store = Store(.voice)
        XCTAssertThrowsError(try Preference.ensure(.text, in: store, knownSchema: true) {
            throw SkydiveBridgeError.notClosed(current: .working)
        })
        XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: true) { store.isManaged = true }, .changed)
        store.isManaged = false
        XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: true) {
            store.effective = .voiceWithEditor
            store.local = .voiceWithEditor
        }, .changed)
        XCTAssertEqual(store.writes, 0)
    }

    func testUnconfirmedPreferencesAreNeverReportedAsUpdatedOrRetried() {
        for attempt in [1, 2] {
            let store = Store(.voice)
            store.synchronizeFailure = attempt
            XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: true) {}, .synchronizeFailed)
            XCTAssertEqual(store.writes, attempt - 1)
        }
        let ignored = Store(.voice)
        ignored.persist = false
        XCTAssertEqual(Preference.ensure(.text, in: ignored, knownSchema: true) {}, .readbackFailed)
        XCTAssertEqual(ignored.writes, 1)
    }

    func testSingleKeyWriteAndFreshReadPreserveSiblingAndLegacyKeysInAnIsolatedDomain() {
        let id = UUID()
        let app = "com.alwaysdive.tests.\(id.uuidString)" as CFString
        let user = kCFPreferencesCurrentUser
        let host = kCFPreferencesAnyHost
        let input = "skydive.launcherInput" as CFString
        let legacy = "skydive.opensWithVoice" as CFString
        let unrelated = "unrelated.example" as CFString
        defer {
            for key in [input, legacy, unrelated] {
                CFPreferencesSetValue(key, nil, app, user, host)
            }
            _ = CFPreferencesSynchronize(app, user, host)
        }
        CFPreferencesSetValue(input, "voiceWithEditor" as CFString, app, user, host)
        CFPreferencesSetValue(legacy, kCFBooleanTrue, app, user, host)
        CFPreferencesSetValue(unrelated, "untouched" as CFString, app, user, host)
        XCTAssertTrue(CFPreferencesSynchronize(app, user, host))
        let store = Preference.Domain(isolatedTestID: id)
        XCTAssertEqual(store.local, .voiceWithEditor)
        XCTAssertEqual(Preference.ensure(.text, in: store, knownSchema: false) {}, .updated)
        let fresh = Preference.Domain(isolatedTestID: id)
        XCTAssertEqual(Preference.ensure(.text, in: fresh, knownSchema: false) { XCTFail() }, .alreadyText)
        XCTAssertEqual(CFPreferencesCopyValue(input, app, user, host) as? String, "text")
        XCTAssertEqual(Preference.ensure(.voiceWithEditor, in: fresh, knownSchema: false) {}, .updated)
        let reopened = Preference.Domain(isolatedTestID: id)
        XCTAssertEqual(Preference.ensure(.voiceWithEditor, in: reopened, knownSchema: false) {
            XCTFail()
        }, .alreadyVoiceWithEditor)
        XCTAssertEqual(CFPreferencesCopyValue(input, app, user, host) as? String, "voiceWithEditor")
        XCTAssertEqual(CFPreferencesCopyValue(legacy, app, user, host) as? Bool, true)
        XCTAssertEqual(CFPreferencesCopyValue(unrelated, app, user, host) as? String, "untouched")
    }
}
