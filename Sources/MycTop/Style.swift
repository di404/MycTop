import AppKit
import SwiftUI

extension Color {
    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
    static let meter = dynamic(light: NSColor(srgbRed: 0.05, green: 0.47, blue: 0.53, alpha: 1),
                               dark: NSColor(srgbRed: 0.36, green: 0.78, blue: 0.80, alpha: 1))
    static let caution = dynamic(light: NSColor(srgbRed: 0.76, green: 0.42, blue: 0.0, alpha: 1),
                                 dark: NSColor(srgbRed: 1.0, green: 0.70, blue: 0.28, alpha: 1))
    static let alarm = dynamic(light: NSColor(srgbRed: 0.80, green: 0.16, blue: 0.16, alpha: 1),
                               dark: NSColor(srgbRed: 1.0, green: 0.42, blue: 0.38, alpha: 1))
    static let track = Color.primary.opacity(0.10)
}

extension Severity {
    var color: Color {
        switch self { case .normal: .meter; case .warning: .caution; case .critical: .alarm }
    }
    /// For numbers and text, which stay neutral until something needs attention.
    var textColor: Color { self == .normal ? .primary : color }
    static func load(_ value: Double) -> Severity { value > 0.85 ? .critical : value > 0.5 ? .warning : .normal }
}

extension MemoryPressure {
    var severity: Severity {
        switch self { case .normal: .normal; case .warning: .warning; case .critical: .critical }
    }
}

enum Format {
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    static func watts(_ v: Double) -> String { String(format: v < 9.95 ? "%.1f W" : "%.0f W", v) }
    static func memory(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824
        return gb >= 0.95 ? String(format: "%.1f GB", gb) : "\(Int(Double(bytes) / 1_048_576)) MB"
    }
    static func disk(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1e9
        return gb >= 1000 ? String(format: "%.1f TB", gb / 1000) : String(format: "%.0f GB", gb)
    }
    static func rate(_ v: Double) -> String {
        v >= 1e6 ? String(format: "%.1f MB/s", v / 1e6) : String(format: "%.0f KB/s", v / 1e3)
    }
    static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) 小时 \(minutes % 60) 分" : "\(minutes) 分钟"
    }
}

@MainActor
enum IconCache {
    private static var icons: [String: NSImage] = [:]
    static func icon(_ path: String) -> NSImage {
        if let icon = icons[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        icon.size = NSSize(width: 32, height: 32)
        icons[path] = icon
        return icon
    }
}
