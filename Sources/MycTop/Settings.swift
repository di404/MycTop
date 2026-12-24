import Observation
import ServiceManagement
import SwiftUI

enum GlassStyle: String {
    case regular, clear
}

enum Orientation: String {
    case vertical, horizontal
}

enum DockEdge: String {
    case left, right, top
}

@MainActor @Observable
final class Settings {
    @ObservationIgnored private let store = UserDefaults.standard
    @ObservationIgnored var onGlassChange: () -> Void = {}
    @ObservationIgnored var onLayoutChange: () -> Void = {}

    var isCompact: Bool { didSet { store.set(isCompact, forKey: "compact") } }
    var glass: GlassStyle { didSet { store.set(glass.rawValue, forKey: "glass"); onGlassChange() } }
    var sort: ProgramSort { didSet { store.set(sort.rawValue, forKey: "sort") } }
    var orientation: Orientation {
        didSet {
            store.set(orientation.rawValue, forKey: "orientation")
            if orientation == .vertical && dockEdge == .top {
                dockEdge = lastSideEdge
            }
            onLayoutChange()
        }
    }
    var dockEdge: DockEdge {
        didSet {
            store.set(dockEdge.rawValue, forKey: "dockEdge")
            if dockEdge == .left || dockEdge == .right {
                lastSideEdge = dockEdge
            }
            onLayoutChange()
        }
    }
    /// Distance from the top of the usable screen area (used when docked to left/right).
    @ObservationIgnored var topOffset: Double { didSet { store.set(topOffset, forKey: "topOffset") } }
    /// Normalized horizontal center (0...1) along the usable screen width (used when docked to top).
    @ObservationIgnored var topAnchor: Double { didSet { store.set(topAnchor, forKey: "topAnchor") } }
    @ObservationIgnored private var lastSideEdge: DockEdge {
        didSet { store.set(lastSideEdge.rawValue, forKey: "lastSideEdge") }
    }

    init() {
        store.register(defaults: ["topOffset": 10.0, "topAnchor": 0.5])
        isCompact = store.bool(forKey: "compact")
        glass = store.string(forKey: "glass").flatMap(GlassStyle.init) ?? .regular
        sort = store.string(forKey: "sort").flatMap(ProgramSort.init) ?? .cpu
        let initialOrientation = store.string(forKey: "orientation").flatMap(Orientation.init) ?? .vertical
        let savedSide = store.string(forKey: "lastSideEdge").flatMap(DockEdge.init)
        let resolvedSide: DockEdge = (savedSide == .left || savedSide == .right) ? savedSide! : .right
        var initialEdge = store.string(forKey: "dockEdge").flatMap(DockEdge.init) ?? .right
        if initialOrientation == .vertical && initialEdge == .top {
            initialEdge = resolvedSide
        }
        orientation = initialOrientation
        dockEdge = initialEdge
        lastSideEdge = (initialEdge == .left || initialEdge == .right) ? initialEdge : resolvedSide
        topOffset = store.double(forKey: "topOffset")
        topAnchor = store.double(forKey: "topAnchor")
    }

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSApp.activate()
                NSAlert(error: error).runModal()
            }
        }
    }
}

struct SettingsMenu: View {
    @Bindable var settings: Settings

    var body: some View {
        Picker("方向", selection: $settings.orientation) {
            Text("竖排").tag(Orientation.vertical)
            Text("横排").tag(Orientation.horizontal)
        }
        .pickerStyle(.menu)
        if #available(macOS 26, *) {
            Picker("背景", selection: $settings.glass) {
                Text("标准").tag(GlassStyle.regular)
                Text("通透").tag(GlassStyle.clear)
            }
            .pickerStyle(.menu)
        }
        Divider()
        Toggle("登录时自动打开", isOn: $settings.opensAtLogin)
        Divider()
        Button("退出 MycTop") { NSApp.terminate(nil) }
    }
}
