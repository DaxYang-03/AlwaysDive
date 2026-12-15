import Foundation

/// Factory constructing `SkydiveBridgeProtocol` instances for either real Skydive
/// (`com.openai.sky.dive`) or MockSkydive (`com.alwaysdive.mockskydive`).
public struct SkydiveBridgeFactory: SkydiveBridgeBuilding, Sendable {
    public init() {}

    public func makeBridge(config: SkydiveBridgeConfig) -> any SkydiveBridgeProtocol {
        RealSkydiveBridge(config: config)
    }

    public static func makeRealBridge(
        wakeShortcut: SkydiveWakeShortcut = .defaultControlSpace
    ) -> RealSkydiveBridge {
        RealSkydiveBridge(
            config: SkydiveBridgeConfig(
                targetMode: .real,
                bundleIdentifier: SkydiveTargetMode.real.defaultBundleIdentifier,
                wakeShortcut: wakeShortcut
            )
        )
    }

    public static func makeMockBridge(
        wakeShortcut: SkydiveWakeShortcut = .defaultControlSpace
    ) -> RealSkydiveBridge {
        RealSkydiveBridge(
            config: SkydiveBridgeConfig(
                targetMode: .mock,
                bundleIdentifier: SkydiveTargetMode.mock.defaultBundleIdentifier,
                wakeShortcut: wakeShortcut
            )
        )
    }
}
