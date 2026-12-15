import AppKit

@MainActor
final class MockWorkingOverlayPanel: NSPanel {
    private static let panelWidth: CGFloat = 380
    private static let panelHeight: CGFloat = 44
    private static let topOffset: CGFloat = 14

    private let statusLabel = NSTextField(labelWithString: "")

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configurePanel()
        buildLayout()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func showWorking(command: String, reportVisibility: Bool) {
        let preview = command.count > 44 ? String(command.prefix(44)) + "..." : command
        statusLabel.stringValue = "MockSkydive 执行中: \(preview)"
        positionTopCenter()
        orderFrontRegardless()
        // The unconfirmed fixture deliberately leaves AXHidden unspecified.
        if reportVisibility { setAccessibilityHidden(false) }
    }

    func hide() {
        orderOut(nil)
    }

    private func configurePanel() {
        // Mirrors real Skydive working overlay / agent cursor at CGWindowLevel 105.
        level = NSWindow.Level(rawValue: 105)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        title = "MockSkydive Working Overlay"
        setAccessibilityIdentifier("mock-skydive-working-overlay")
    }

    private func buildLayout() {
        let visualEffect = NSVisualEffectView(
            frame: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight)
        )
        visualEffect.material = .hudWindow
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 12
        visualEffect.layer?.masksToBounds = true
        visualEffect.layer?.borderWidth = 1
        visualEffect.layer?.borderColor = NSColor.systemGreen.withAlphaComponent(0.55).cgColor
        contentView = visualEffect

        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .labelColor
        statusLabel.alignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        visualEffect.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor, constant: 14),
            statusLabel.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor, constant: -14),
            statusLabel.centerYAnchor.constraint(equalTo: visualEffect.centerYAnchor),
        ])
    }

    private func positionTopCenter() {
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let originX = frame.midX - (Self.panelWidth / 2.0)
        let originY = frame.maxY - Self.panelHeight - Self.topOffset
        setFrameOrigin(NSPoint(x: round(originX), y: round(originY)))
    }
}
