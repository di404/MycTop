import SwiftUI

struct RootView: View {
    let monitor: Monitor
    let settings: Settings
    let onResize: (CGSize) -> Void

    var body: some View {
        Group {
            if settings.isCompact {
                CompactView(monitor: monitor, orientation: settings.orientation) { settings.isCompact = false }
            } else {
                PanelView(monitor: monitor, settings: settings)
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onResize($0) }
    }
}

struct PanelView: View {
    let monitor: Monitor
    @Bindable var settings: Settings
    private var now: Snapshot { monitor.now }

    var body: some View {
        Group {
            if settings.orientation == .vertical {
                VStack(alignment: .leading, spacing: 18) {
                    processor
                    memory
                    power
                    details
                    programs
                }
                .padding(16)
                .frame(width: 280)
            } else {
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 16) {
                        processor
                        memory
                        power
                    }
                    .frame(width: 260)

                    Divider()

                    VStack(alignment: .leading, spacing: 16) {
                        details
                        programs
                    }
                    .frame(width: 260)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
            }
        }
    }

    private var processor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Heading("处理器", value: Format.percent(now.cpu), color: monitor.cpuSeverity.textColor)
            Sparkline(values: monitor.cpuHistory, ceiling: 1, color: monitor.cpuSeverity.color)
                .frame(height: 36)
            CoreBars(cores: now.cores, efficiencyCores: now.efficiencyCores).frame(height: 18)
        }
    }

    private var memory: some View {
        let tint = now.memoryPressure.severity.color
        return VStack(alignment: .leading, spacing: 8) {
            Heading("内存", value: Format.memory(now.memoryUsed), suffix: "/ \(now.memoryTotal / 1_073_741_824) GB",
                    color: now.memoryPressure.severity.textColor)
            Breakdown(parts: [("程序", now.memoryApp), ("系统", now.memoryWired), ("压缩", now.memoryCompressed)]
                        .map { .init(name: $0.0, amount: Double($0.1), label: Format.memory($0.1)) },
                      total: Double(now.memoryTotal), tint: tint)
            if now.swapUsed > 0 {
                Row("借用磁盘", Format.memory(now.swapUsed))
            }
        }
    }

    @ViewBuilder private var power: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let watts = monitor.power?.total ?? now.systemWatts {
                Heading("整机功耗", value: Format.watts(watts), color: monitor.powerSeverity.textColor)
                Sparkline(values: monitor.powerHistory, ceiling: max(30, (monitor.powerHistory.max() ?? 0) * 1.15),
                          color: monitor.powerSeverity.color)
                    .frame(height: 28)
            }
            if let p = monitor.power {
                Breakdown(parts: [("芯片", p.chip), ("屏幕", p.screen), ("其他", p.other)]
                            .map { .init(name: $0.0, amount: $0.1, label: String(format: "%.1f W", $0.1)) },
                          total: p.total, tint: monitor.powerSeverity.color)
            }
            if let battery = now.battery {
                HStack(spacing: 5) {
                    Image(systemName: batterySymbol(battery)).foregroundStyle(battery.level < 0.2 && !battery.isPluggedIn ? Color.alarm : .secondary)
                    Text(Format.percent(battery.level)).monospacedDigit()
                    Spacer()
                    Text(batteryText(battery)).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.system(size: 11.5))
            }
        }
    }

    private func batterySymbol(_ b: Battery) -> String {
        if b.isPluggedIn { return "battery.100percent.bolt" }
        return b.level > 0.85 ? "battery.100percent" : b.level > 0.6 ? "battery.75percent"
            : b.level > 0.35 ? "battery.50percent" : b.level > 0.1 ? "battery.25percent" : "battery.0percent"
    }

    private func batteryText(_ b: Battery) -> String {
        if b.isCharging { return b.minutesRemaining.map { "\(Format.duration($0))后充满" } ?? "正在充电" }
        if b.isPluggedIn { return "已接电源" }
        return b.minutesRemaining.map { "还能用 \(Format.duration($0))" } ?? "正在用电池"
    }

    private var details: some View {
        VStack(spacing: 6) {
            if let gpu = now.gpu {
                Row("显卡", [Format.percent(gpu), now.gpuWatts.map(Format.watts)].compactMap { $0 }.joined(separator: "   "),
                    color: monitor.gpuSeverity.textColor)
            }
            if let t = now.temperature {
                Row("芯片温度", "\(Int(t.rounded())) °C", color: monitor.temperatureSeverity.textColor)
            }
            if let fan = now.fans.max() {
                Row("风扇", fan < 1 ? "未转动" : "\(Int(fan)) 转/分")
            }
            if let down = now.downloadRate, let up = now.uploadRate {
                Row("网络", "↓ \(Format.rate(down))   ↑ \(Format.rate(up))")
            }
            if let free = now.diskFree, let total = now.diskTotal {
                let ratio = Double(free) / Double(total)
                Row("磁盘剩余", Format.disk(free), color: ratio < 0.05 ? .alarm : ratio < 0.1 ? .caution : .primary)
            }
        }
    }

    private var programs: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("程序排序", selection: $settings.sort) {
                ForEach(ProgramSort.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            let apps = monitor.top(settings.sort, count: 6)
            let largest = apps.first.map(amount) ?? 1
            VStack(spacing: 2) {
                ForEach(0..<6, id: \.self) { i in
                    if i < apps.count {
                        ProgramRow(app: apps[i], value: label(apps[i]), fraction: amount(apps[i]) / max(largest, 0.0001), settings: settings)
                    } else {
                        Color.clear.frame(height: ProgramRow.height)
                    }
                }
            }
        }
    }

    private func amount(_ app: AppUsage) -> Double {
        switch settings.sort { case .cpu: app.cpu; case .memory: Double(app.memory); case .energy: app.watts ?? 0 }
    }

    private func label(_ app: AppUsage) -> String {
        switch settings.sort {
        case .cpu: String(format: "%.1f%%", app.cpu / Double(max(now.cores.count, 1)) * 100)
        case .memory: Format.memory(app.memory)
        case .energy: String(format: "%.2f W", app.watts ?? 0)
        }
    }
}

struct ProgramRow: View {
    static let height: CGFloat = 24
    let app: AppUsage
    let value: String
    let fraction: Double
    let settings: Settings

    var body: some View {
        HStack(spacing: 7) {
            icon.frame(width: 16, height: 16)
            Text(app.identity.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            Text(value).monospacedDigit()
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 6)
        .frame(height: Self.height)
        .background(alignment: .leading) {
            GeometryReader { g in
                RoundedRectangle(cornerRadius: 5).fill(Color.meter.opacity(0.16))
                    .frame(width: max(5, g.size.width * min(1, max(0, fraction))))
            }
        }
        .contentShape(Rectangle())
        .help(app.identity.path)
        .contextMenu {
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.identity.path)])
            }
            if !running.isEmpty {
                Button("退出“\(app.identity.name)”") { running.forEach { $0.terminate() } }
            }
            Divider()
            SettingsMenu(settings: settings)
        }
    }

    /// Regular apps only: they get the normal quit request and can still ask to save.
    private var running: [NSRunningApplication] {
        app.pids.compactMap(NSRunningApplication.init(processIdentifier:))
            .filter { $0.activationPolicy == .regular && $0.bundleURL?.path == app.identity.path }
    }

    @ViewBuilder private var icon: some View {
        if app.identity.kind == .app {
            Image(nsImage: IconCache.icon(app.identity.path)).resizable().interpolation(.high)
        } else {
            Image(systemName: app.identity.kind == .system ? "gearshape.fill" : "terminal.fill")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

struct CompactView: View {
    let monitor: Monitor
    let orientation: Orientation
    let expand: () -> Void

    var body: some View {
        let now = monitor.now
        let memory = Double(now.memoryUsed) / Double(now.memoryTotal)
        Group {
            if orientation == .vertical {
                VStack(spacing: 14) {
                    metrics(now: now, memory: memory)
                }
                .padding(.vertical, 14)
                .frame(width: 58)
            } else {
                HStack(alignment: .top, spacing: 14) {
                    metrics(now: now, memory: memory)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        // Clicks and drags are told apart by SidePanel; this is for assistive technology.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("展开监控面板")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, expand)
    }

    @ViewBuilder
    private func metrics(now: Snapshot, memory: Double) -> some View {
        gauge("处理器", Format.percent(now.cpu), now.cpu, monitor.cpuSeverity)
        gauge("内存", Format.percent(memory), memory, now.memoryPressure.severity)
        if let gpu = now.gpu { gauge("显卡", Format.percent(gpu), gpu, monitor.gpuSeverity) }
        if let w = now.systemWatts { plain("功耗", Format.watts(w), monitor.powerSeverity) }
        if let t = now.temperature { plain("温度", "\(Int(t.rounded()))°", monitor.temperatureSeverity) }
    }

    private func plain(_ name: String, _ value: String, _ severity: Severity) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(severity.textColor)
            Text(name).font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .frame(minWidth: orientation == .horizontal ? 38 : nil)
    }

    private func gauge(_ name: String, _ value: String, _ fraction: Double, _ severity: Severity) -> some View {
        VStack(spacing: 4) {
            plain(name, value, severity)
            Capsule().fill(Color.track).frame(width: 34, height: 4)
                .overlay(alignment: .leading) { Capsule().fill(severity.color).frame(width: 34 * min(1, max(0.06, fraction))) }
        }
    }
}

// MARK: - Pieces

private struct Heading: View {
    let title: String, value: String, suffix: String?, color: Color
    init(_ title: String, value: String, suffix: String? = nil, color: Color) {
        self.title = title; self.value = value; self.suffix = suffix; self.color = color
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.system(size: 20, weight: .semibold)).monospacedDigit().foregroundStyle(color)
            if let suffix { Text(suffix).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
    }
}

private struct Row: View {
    let title: String, value: String, color: Color
    init(_ title: String, _ value: String, color: Color = .primary) { self.title = title; self.value = value; self.color = color }
    var body: some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(color)
        }
        .font(.system(size: 11.5))
    }
}

/// Stacked bar with its legend; parts get lighter shades of one tint.
private struct Breakdown: View {
    struct Part { var name: String, amount: Double, label: String }
    let parts: [Part], total: Double, tint: Color
    private func shade(_ i: Int) -> Color { tint.opacity([1, 0.65, 0.38][i]) }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { g in
                HStack(spacing: 1) {
                    ForEach(parts.indices, id: \.self) { i in
                        shade(i).frame(width: g.size.width * min(1, parts[i].amount / max(total, 0.001)))
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: g.size.width, alignment: .leading)
                .background(Color.track)
                .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .frame(height: 8)
            HStack(spacing: 0) {
                ForEach(parts.indices, id: \.self) { i in
                    if i > 0 { Spacer() }
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5).fill(shade(i)).frame(width: 7, height: 7)
                        Text(parts[i].name).foregroundStyle(.secondary)
                        Text(parts[i].label).monospacedDigit()
                    }
                }
            }
            .font(.system(size: 10.5))
        }
    }
}

/// Newest sample at the right edge; the left stays empty until enough history exists.
private struct Sparkline: View {
    let values: [Double], ceiling: Double, color: Color

    var body: some View {
        Canvas { context, size in
            var base = Path()
            base.move(to: CGPoint(x: 0, y: size.height - 0.5))
            base.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
            context.stroke(base, with: .color(.track), lineWidth: 1)
            guard values.count > 1 else { return }

            let step = size.width / Double(Monitor.historyLength - 1)
            let points = values.enumerated().map { i, v in
                CGPoint(x: size.width - Double(values.count - 1 - i) * step,
                        y: 1 + (size.height - 2) * (1 - min(1, max(0, v / ceiling))))
            }
            var line = Path()
            line.addLines(points)
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: points[0].x, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(color.opacity(0.18)))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

private struct CoreBars: View {
    let cores: [Double], efficiencyCores: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(cores.indices, id: \.self) { i in
                GeometryReader { g in
                    RoundedRectangle(cornerRadius: 2).fill(Color.track)
                        .overlay(alignment: .bottom) {
                            Color.meter.frame(height: g.size.height * cores[i])
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                }
                if i == efficiencyCores - 1 { Color.clear.frame(width: 4) }
            }
        }
    }
}
