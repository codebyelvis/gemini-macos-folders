import AppKit
import SwiftUI

@MainActor
public final class HUDPanel: NSPanel, NSWindowDelegate {
    public static let defaultSize = CGSize(width: 460, height: 520)

    private let onResignKeyCallback: @MainActor () -> Void
    private let onKeyDownCallback: @MainActor (NSEvent) -> Bool
    private var keyMonitor: Any?
    private var ignoreResignUntil: Date = .distantPast

    public init<Content: View>(
        rootView: Content,
        onResignKey: @escaping @MainActor () -> Void,
        onKeyDown: @escaping @MainActor (NSEvent) -> Bool
    ) {
        self.onResignKeyCallback = onResignKey
        self.onKeyDownCallback = onKeyDown
        super.init(contentRect: NSRect(origin: .zero, size: Self.defaultSize), styleMask: [.borderless], backing: .buffered, defer: false)

        delegate = self
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true

        let glass = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.defaultSize))
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 14
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 1
        glass.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor

        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: glass.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        contentView = glass
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public func showAsKeyPanel() {
        ignoreResignUntil = Date().addingTimeInterval(0.30)
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isVisible, self.isKeyWindow else { return event }
                if let client = self.firstResponder as? NSTextInputClient, client.hasMarkedText() { return event }
                return MainActor.assumeIsolated { self.onKeyDownCallback(event) } ? nil : event
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        orderFrontRegardless()
        makeKeyAndOrderFront(nil)
    }

    public override func orderOut(_ sender: Any?) {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor); keyMonitor = nil }
        super.orderOut(sender)
    }

    public func windowDidResignKey(_ notification: Notification) {
        guard Date() >= ignoreResignUntil else { return }
        onResignKeyCallback()
    }

    public static func computeFrame(mainWindowFrame: CGRect?, panelSize: CGSize, screens: [CGRect], fallbackMouseLocation: CGPoint?) -> CGRect {
        let targetScreen: CGRect
        if let win = mainWindowFrame, !win.isEmpty, !screens.isEmpty {
            targetScreen = screens.max(by: { intersectionArea($0, win) < intersectionArea($1, win) }) ?? screens[0]
        } else if let mouse = fallbackMouseLocation, let hit = screens.first(where: { $0.contains(mouse) }) {
            targetScreen = hit
        } else {
            targetScreen = screens.first ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        }

        let inset = targetScreen.insetBy(dx: 16, dy: 16)
        let bounds = (inset.width >= panelSize.width && inset.height >= panelSize.height) ? inset : targetScreen
        let centerRef = (mainWindowFrame.flatMap { $0.isEmpty ? nil : $0 }) ?? bounds
        let rawX = centerRef.midX - panelSize.width / 2
        let rawY = centerRef.midY - panelSize.height / 2
        let clampedX = min(max(rawX, bounds.minX), max(bounds.minX, bounds.maxX - panelSize.width))
        let clampedY = min(max(rawY, bounds.minY), max(bounds.minY, bounds.maxY - panelSize.height))
        return CGRect(x: round(clampedX), y: round(clampedY), width: panelSize.width, height: panelSize.height)
    }

    private static func intersectionArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        return inter.isNull ? 0 : inter.width * inter.height
    }
}
