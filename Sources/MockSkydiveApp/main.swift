import AppKit

MainActor.assumeIsolated {
    let config = MockSkydiveConfig.parse()
    let app = NSApplication.shared
    let delegate = MockSkydiveAppDelegate(config: config)
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}
