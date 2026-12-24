import Foundation

struct Snapshot {
    var cpu = 0.0                       // 0...1 of the whole machine
    var cores: [Double] = []            // efficiency cores first
    var efficiencyCores = 0

    var memoryTotal: UInt64 = 1
    var memoryApp: UInt64 = 0
    var memoryWired: UInt64 = 0
    var memoryCompressed: UInt64 = 0
    var memoryUsed: UInt64 { memoryApp + memoryWired + memoryCompressed }
    var swapUsed: UInt64 = 0
    var memoryPressure = MemoryPressure.normal

    var gpu: Double?
    var gpuWatts: Double?
    var systemWatts: Double?
    var chipWatts: Double?
    var screenWatts: Double?            // built-in display backlight
    var temperature: Double?
    var fans: [Double] = []
    var thermal = ProcessInfo.ThermalState.nominal

    var battery: Battery?
    var downloadRate: Double?
    var uploadRate: Double?
    var diskFree: Int64?
    var diskTotal: Int64?

    var apps: [AppUsage] = []
}

enum MemoryPressure: Int32 { case normal = 1, warning = 2, critical = 4 }

struct Battery {
    var level: Double
    var isCharging: Bool
    var isPluggedIn: Bool
    var minutesRemaining: Int?
}

struct AppIdentity: Hashable {
    enum Kind { case app, system, tool }
    var path: String
    var name: String
    var kind: Kind
}

/// One row of the program list: every process that belongs to the same app bundle or executable.
struct AppUsage: Identifiable {
    var identity: AppIdentity
    var pids: [pid_t] = []
    var cpu = 0.0                       // in cores: 1 = one core fully busy
    var memory: UInt64 = 0
    var watts: Double?
    var id: String { identity.path }
}
