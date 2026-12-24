import AppKit

/// Liquid Glass background that is light over light content and dark over dark content.
///
/// Glass of the wrong brightness turns muddy grey, and the system only adapts glass to content inside
/// the same window. A backdrop layer tracks the average luminance behind the window, and a wide
/// hysteresis band prevents flickering when the background sits near the midpoint.
@available(macOS 26, *)
final class GlassBackground: NSView {
    private static let darkThreshold: CGFloat = 0.35
    private static let lightThreshold: CGFloat = 0.65

    private let sensor = LumaSensor()
    private let softener = BackdropView()
    private let glass = NSGlassEffectView()
    private let scrim = Scrim()
    private var isDark: Bool?

    init(size: CGSize, radius: CGFloat, content: NSView) {
        super.init(frame: NSRect(origin: .zero, size: size))
        for view in [sensor, softener] {
            view.wantsLayer = true
            view.layer?.cornerRadius = radius
            view.layer?.masksToBounds = true
        }
        for view in [sensor, softener, glass, scrim, content] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
        }
        scrim.wantsLayer = true
        scrim.layer?.cornerRadius = radius
        scrim.addSubview(content)
        glass.cornerRadius = radius
        glass.contentView = scrim

        addSubview(sensor)
        addSubview(softener)
        addSubview(glass)

        sensor.onLuma = { [weak self] luma in self?.updateAppearance(luma: luma) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func apply(_ style: GlassStyle) {
        softener.isHidden = style != .clear
        glass.style = .regular
        scrim.strength = 0
        guard style == .clear else { return }
        // The public clear style blurs windows behind it even more than the regular one. This variant is
        // see-through and only bends the edges; the scrim and a light blur keep text readable on top.
        if glass.responds(to: NSSelectorFromString("set_variant:")) {
            glass.setValue(11, forKey: "_variant")
            scrim.strength = 0.2
        } else {
            glass.style = .clear
        }
    }

    private func updateAppearance(luma: CGFloat) {
        let next: Bool
        switch isDark {
        case nil: next = luma < (Self.darkThreshold + Self.lightThreshold) / 2
        case true: next = luma <= Self.lightThreshold
        case false: next = luma < Self.darkThreshold
        }
        guard next != isDark else { return }
        isDark = next
        appearance = NSAppearance(named: next ? .darkAqua : .aqua)
    }
}

private final class Scrim: NSView {
    var strength: CGFloat = 0 { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = NSColor(white: isDark ? 0.08 : 1, alpha: strength).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Reports the average luminance of what is behind the window without altering its appearance.
private final class LumaSensor: NSView {
    var onLuma: ((CGFloat) -> Void)?
    private let backdrop: CALayer?
    private let proxy = Proxy()

    override init(frame: NSRect) {
        backdrop = Backdrop.lumaSensor()
        super.init(frame: frame)
        wantsLayer = true
        proxy.onLuma = { [weak self] luma in self?.onLuma?(luma) }
        if let backdrop {
            backdrop.delegate = proxy
            layer?.addSublayer(backdrop)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit {
        backdrop?.delegate = nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop?.frame = bounds
        CATransaction.commit()
    }

    private final class Proxy: NSObject, CALayerDelegate {
        var onLuma: ((CGFloat) -> Void)?

        @objc(backdropLayer:didChangeLuma:)
        func backdropLayer(_ layer: CALayer, didChangeLuma luma: CGFloat) {
            if Thread.isMainThread {
                onLuma?(luma)
            } else {
                DispatchQueue.main.async { [weak self] in self?.onLuma?(luma) }
            }
        }
    }
}

/// Slightly blurred copy of what is behind the window.
private final class BackdropView: NSView {
    private let backdrop = Backdrop.layer(filters: [Backdrop.filter("gaussianBlur", ["inputRadius": 3, "inputNormalizeEdges": true])])

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        if let backdrop { layer?.addSublayer(backdrop) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop?.frame = bounds
        CATransaction.commit()
    }
}

/// Layers that show filtered screen content from behind the window. The system has no public API for
/// this; everything returns nil if a future version drops it.
private enum Backdrop {
    static func layer(filters: [NSObject?] = [], properties: [(String, Any)] = []) -> CALayer? {
        guard let type = NSClassFromString("CABackdropLayer") as? CALayer.Type else { return nil }
        let layer = type.init()
        let defaults: [(String, Any)] = [("windowServerAware", true), ("scale", 0.25)]
        for (key, value) in defaults + properties {
            let setter = "set" + key.prefix(1).uppercased() + key.dropFirst() + ":"
            guard layer.responds(to: NSSelectorFromString(setter)) else { return nil }
            layer.setValue(value, forKey: key)
        }
        let available = filters.compactMap { $0 }
        guard available.count == filters.count else { return nil }
        if !available.isEmpty { layer.filters = available }
        return layer
    }

    static func filter(_ name: String, _ values: [String: Any] = [:]) -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard let type = NSClassFromString("CAFilter") as? NSObject.Type, type.responds(to: make),
              let filter = type.perform(make, with: name)?.takeUnretainedValue() as? NSObject else { return nil }
        for (key, value) in values { filter.setValue(value, forKey: key) }
        return filter
    }

    /// An unfiltered backdrop layer at minimal non-zero opacity so the compositor tracks the
    /// luminance behind the window while leaving pixels visually unchanged.
    static func lumaSensor() -> CALayer? {
        guard let layer = layer(properties: [("tracksLuma", true)]) else { return nil }
        layer.opacity = 0.01
        return layer
    }
}
