import Foundation
import Observation

enum Severity { case normal, warning, critical }
/// Averaged over ten seconds: the sensors update at different moments, so subtracting single
/// readings from each other would make the remainder jump around.
struct PowerBreakdown {
    var total: Double, chip: Double, screen: Double
    var other: Double { max(0, total - chip - screen) }
}

enum ProgramSort: String, CaseIterable, Identifiable {
    case cpu = "处理器", memory = "内存", energy = "功耗"
    var id: String { rawValue }
}

@MainActor @Observable
final class Monitor {
    static let interval = 2.0
    static let historyLength = 90

    private(set) var now = Snapshot()
    @ObservationIgnored private(set) var hasData = false
    @ObservationIgnored var onFirstData: () -> Void = {}
    private(set) var cpuHistory: [Double] = []
    private(set) var powerHistory: [Double] = []
    private(set) var power: PowerBreakdown?
    private(set) var gpuHistory: [Double] = []

    @ObservationIgnored private let sampler = SystemSampler()
    @ObservationIgnored private let queue = DispatchQueue(label: "sampler", qos: .utility)
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var recentPower: [PowerBreakdown] = []

    func start() {
        guard timer == nil else { return }
        let sampler = sampler
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // Every rate needs two samples, so the first tick takes both, a short moment apart.
        var isPriming = true
        timer.setEventHandler { [weak self] in
            if isPriming {
                sampler.reset()
                _ = sampler.sample()
                isPriming = false
                Thread.sleep(forTimeInterval: 0.4)
            }
            let snapshot = sampler.sample()
            DispatchQueue.main.async { self?.accept(snapshot) }
        }
        timer.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(200))
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func top(_ sort: ProgramSort, count: Int) -> [AppUsage] {
        let apps = now.apps
        let ordered = switch sort {
        case .cpu: apps.sorted { $0.cpu > $1.cpu }
        case .memory: apps.sorted { $0.memory > $1.memory }
        case .energy: apps.filter { $0.watts != nil }.sorted { $0.watts! > $1.watts! }
        }
        return Array(ordered.prefix(count))
    }

    private func accept(_ snapshot: Snapshot) {
        now = snapshot
        push(snapshot.cpu, to: &cpuHistory)
        if let watts = snapshot.systemWatts { push(watts, to: &powerHistory) }
        if let total = snapshot.systemWatts, let chip = snapshot.chipWatts, let screen = snapshot.screenWatts {
            recentPower = (recentPower + [PowerBreakdown(total: total, chip: chip, screen: screen)]).suffix(5)
            let n = Double(recentPower.count)
            let mean = { (part: KeyPath<PowerBreakdown, Double>) in self.recentPower.reduce(0) { $0 + $1[keyPath: part] } / n }
            power = PowerBreakdown(total: mean(\.total), chip: mean(\.chip), screen: mean(\.screen))
        } else {
            power = nil
        }
        if let gpu = snapshot.gpu { push(gpu, to: &gpuHistory) }
        if !hasData {
            hasData = true
            onFirstData()
        }
    }

    private func push(_ value: Double, to history: inout [Double]) {
        history.append(value)
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
    }

    /// Load colours use the last ten seconds, so a momentary spike does not raise an alarm.
    private func recentSeverity(_ history: [Double]) -> Severity {
        let recent = history.suffix(5)
        return .load(recent.reduce(0, +) / Double(max(recent.count, 1)))
    }
    var cpuSeverity: Severity { recentSeverity(cpuHistory) }
    var gpuSeverity: Severity { recentSeverity(gpuHistory) }
    var temperatureSeverity: Severity {
        if now.thermal == .serious || now.thermal == .critical { return .critical }
        let t = now.temperature ?? 0
        return t > 100 ? .critical : t > 90 ? .warning : .normal
    }
    /// Only draining the battery quickly is a concern; on mains power any wattage is fine.
    var powerSeverity: Severity {
        guard let battery = now.battery, !battery.isPluggedIn else { return .normal }
        return (power?.total ?? now.systemWatts ?? 0) > 40 ? .warning : .normal
    }
}
