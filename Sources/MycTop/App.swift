import AppKit
import SwiftUI

@main
enum MycTopApp {
    @MainActor static func main() {
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = Settings()
    private let monitor = Monitor()
    private var panel: SidePanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let panel = SidePanel(monitor: monitor, settings: settings)
        self.panel = panel
        monitor.onFirstData = { [weak self] in self?.apply() }
        settings.onGlassChange = { [weak panel] in panel?.applyGlass() }
        settings.onLayoutChange = { [weak panel] in panel?.dock() }
        apply()

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { panel.dock() }
        }
        // The panel never becomes key, so there is no focus to lose. Global monitors only report clicks
        // that go to other apps, which is exactly "clicked somewhere else".
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let settings = self?.settings, !settings.isCompact else { return }
                settings.isCompact = true
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.monitor.stop() }
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    /// Opening the app while it is already running expands the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        settings.isCompact = false
        return false
    }

    private func apply() {
        panel?.level = .floating
        monitor.start()
        // Before the first sample there is nothing to show but zeros and missing rows.
        if monitor.hasData { panel?.orderFrontRegardless() }
    }
}

/// Borderless panel attached to a screen edge (left/right, or top in horizontal mode). It can be
/// dragged along its edge, snapped to another valid edge, or moved to another screen, and never
/// takes focus from the active app.
@MainActor
final class SidePanel: NSPanel, NSWindowDelegate {
    private static let margin: CGFloat = 10
    private let settings: Settings
    private var contentSize = CGSize(width: 280, height: 600)
    private var isDocking = false
    private var settle: DispatchWorkItem?

    init(monitor: Monitor, settings: Settings) {
        self.settings = settings
        super.init(contentRect: NSRect(origin: .zero, size: contentSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        allowsToolTipsWhenApplicationIsInactive = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        title = "MycTop"

        let menu = NSHostingMenu(rootView: SettingsMenu(settings: settings))
        let host = FirstClickHostingView(rootView: RootView(monitor: monitor, settings: settings) { [weak self] size in
            // Reported in the middle of a layout pass; resizing the window there corrupts the layout.
            DispatchQueue.main.async {
                self?.contentSize = size
                self?.dock()
            }
        })
        host.fallbackMenu = menu
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        contentView = Self.makeBackground(size: contentSize, content: host)
        applyGlass()
        delegate = self
        dock()
    }

    override var canBecomeKey: Bool { false }

    /// The compact strip expands on click and moves on drag.
    override func sendEvent(_ event: NSEvent) {
        guard settings.isCompact, event.type == .leftMouseDown, !event.modifierFlags.contains(.control) else {
            return super.sendEvent(event)
        }
        let start = NSEvent.mouseLocation
        while let next = nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                settings.isCompact = false
                return
            }
            let now = NSEvent.mouseLocation
            if hypot(now.x - start.x, now.y - start.y) > 3 { return performDrag(with: event) }
        }
    }

    func applyGlass() {
        if #available(macOS 26, *) { (contentView as? GlassBackground)?.apply(settings.glass) }
    }

    func dock() {
        guard contentSize.width > 0, let area = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let edge: DockEdge = (settings.orientation == .vertical && settings.dockEdge == .top) ? .right : settings.dockEdge
        let x: CGFloat
        let y: CGFloat
        switch edge {
        case .left:
            x = area.minX + Self.margin
            let lowest = max(area.minY + Self.margin, area.maxY - settings.topOffset - contentSize.height)
            y = min(lowest, area.maxY - contentSize.height)
        case .right:
            x = area.maxX - contentSize.width - Self.margin
            let lowest = max(area.minY + Self.margin, area.maxY - settings.topOffset - contentSize.height)
            y = min(lowest, area.maxY - contentSize.height)
        case .top:
            let idealX = area.minX + area.width * settings.topAnchor - contentSize.width / 2
            let minX = area.minX + Self.margin
            let maxX = max(minX, area.maxX - contentSize.width - Self.margin)
            x = min(max(idealX, minX), maxX)
            y = area.maxY - contentSize.height - Self.margin
        }
        isDocking = true
        setFrame(NSRect(x: x, y: y, width: contentSize.width, height: contentSize.height), display: true)
        isDocking = false
        invalidateShadow()
    }

    func windowDidMove(_ notification: Notification) {
        if !isDocking { settleWhenReleased() }
    }

    private func settleWhenReleased() {
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard NSEvent.pressedMouseButtons == 0 else { return settleWhenReleased() }
            if let area = screen?.visibleFrame {
                let distLeft = abs(frame.minX - (area.minX + Self.margin))
                let distRight = abs(frame.maxX - (area.maxX - Self.margin))
                let distTop = abs(frame.maxY - (area.maxY - Self.margin))

                let nextEdge: DockEdge
                if settings.orientation == .horizontal {
                    if distTop <= distLeft && distTop <= distRight {
                        nextEdge = .top
                    } else {
                        nextEdge = distLeft < distRight ? .left : .right
                    }
                } else {
                    nextEdge = distLeft < distRight ? .left : .right
                }

                if nextEdge == .top {
                    settings.topAnchor = min(1, max(0, (frame.midX - area.minX) / max(area.width, 1)))
                } else {
                    settings.topOffset = max(0, area.maxY - frame.maxY)
                }
                if settings.dockEdge != nextEdge {
                    settings.dockEdge = nextEdge
                } else {
                    dock()
                }
            } else {
                dock()
            }
        }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// Liquid Glass where the system has it, the older blur material elsewhere.
    private static func makeBackground(size: CGSize, content: NSView) -> NSView {
        let radius: CGFloat = 16
        if #available(macOS 26, *) {
            return GlassBackground(size: size, radius: radius, content: content)
        }
        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.maskImage = roundedMask(radius: radius)
        content.frame = blur.bounds
        blur.addSubview(content)
        return blur
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    /// Shown wherever the content has no menu of its own, including the gaps between controls.
    var fallbackMenu: NSMenu?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { super.menu(for: event) ?? fallbackMenu }
}
