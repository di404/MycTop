import CSensors
import Darwin
import Foundation
import IOKit
import IOKit.ps

final class SystemSampler {
    private let processes = ProcessSampler()
    private let host = mach_host_self()
    private var previousTicks: [(busy: UInt32, idle: UInt32)] = []
    private var previousNetwork: (received: UInt64, sent: UInt64, time: Double)?
    private var disk: (free: Int64, total: Int64, time: Double)?
    private let efficiencyCores = Int(SystemSampler.sysctl("hw.nperflevels", Int32.self) ?? 1) == 2
        ? Int(SystemSampler.sysctl("hw.perflevel1.logicalcpu", Int32.self) ?? 0) : 0

    /// Forget counters, so that a pause does not show up as one long averaged interval.
    func reset() {
        processes.reset()
        previousTicks = []
        previousNetwork = nil
    }

    func sample() -> Snapshot {
        var s = Snapshot()
        s.efficiencyCores = efficiencyCores
        readCPU(&s)
        readMemory(&s)
        s.gpu = Self.gpuUtilization()
        var value = 0.0, mean = 0.0
        if mt_gpu_watts(&value) { s.gpuWatts = value }
        if mt_smc_read("PSTR", &value), value > 0 { s.systemWatts = value }
        // Undocumented keys, checked on an M3 Max: PHPC follows CPU load watt for watt with PSTR,
        // It also rises with GPU and memory load. Loading the SSD (reads at 6.5 GB/s) shows up only in the
        // remainder; no key isolates it, nor the fans or Wi-Fi, so the remainder is not split further.
        // PDBR follows display brightness (0.2 W at 5 %, 4.7 W at 100 %).
        if mt_smc_read("PHPC", &value), value > 0 { s.chipWatts = value }
        if mt_smc_read("PDBR", &value) { s.screenWatts = value }
        if mt_die_temperature(&value, &mean) { s.temperature = value }
        for i in 0..<4 { if mt_smc_read("F\(i)Ac", &value) { s.fans.append(value) } else { break } }
        s.thermal = ProcessInfo.processInfo.thermalState
        s.battery = Self.battery()
        readNetwork(&s)
        readDisk(&s)
        s.apps = processes.sample()
        return s
    }

    private func readCPU(_ s: inout Snapshot) {
        var count: natural_t = 0, info: processor_info_array_t?, infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS, let info else { return }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCount) * 4) }
        let ticks = (0..<Int(count)).map { i -> (busy: UInt32, idle: UInt32) in
            let at = { (state: Int32) in UInt32(bitPattern: info[i * Int(CPU_STATE_MAX) + Int(state)]) }
            return (at(CPU_STATE_USER) &+ at(CPU_STATE_SYSTEM) &+ at(CPU_STATE_NICE), at(CPU_STATE_IDLE))
        }
        if previousTicks.count == ticks.count {
            s.cores = zip(ticks, previousTicks).map { now, old in
                let busy = Double(now.busy &- old.busy), idle = Double(now.idle &- old.idle)
                return busy + idle > 0 ? busy / (busy + idle) : 0
            }
            s.cpu = s.cores.reduce(0, +) / Double(max(s.cores.count, 1))
        } else {
            s.cores = ticks.map { _ in 0 }
        }
        previousTicks = ticks
    }

    /// Same accounting as Activity Monitor: app + wired + compressed.
    private func readMemory(_ s: inout Snapshot) {
        s.memoryTotal = ProcessInfo.processInfo.physicalMemory
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        if ok == KERN_SUCCESS {
            let page = UInt64(getpagesize())
            s.memoryApp = UInt64(max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count))) * page
            s.memoryWired = UInt64(stats.wire_count) * page
            s.memoryCompressed = UInt64(stats.compressor_page_count) * page
        }
        s.swapUsed = Self.sysctl("vm.swapusage", xsw_usage.self)?.xsu_used ?? 0
        s.memoryPressure = Self.sysctl("kern.memorystatus_vm_pressure_level", Int32.self).flatMap(MemoryPressure.init) ?? .normal
    }

    private func readNetwork(_ s: inout Snapshot) {
        var received: UInt64 = 0, sent: UInt64 = 0
        guard mt_network_bytes(&received, &sent) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let old = previousNetwork, now > old.time, received >= old.received, sent >= old.sent {
            s.downloadRate = Double(received - old.received) / (now - old.time)
            s.uploadRate = Double(sent - old.sent) / (now - old.time)
        }
        previousNetwork = (received, sent, now)
    }

    private func readDisk(_ s: inout Snapshot) {
        let now = ProcessInfo.processInfo.systemUptime
        if disk == nil || now - disk!.time > 30 {
            let values = try? URL(fileURLWithPath: NSHomeDirectory())
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
            if let free = values?.volumeAvailableCapacityForImportantUsage, let total = values?.volumeTotalCapacity {
                disk = (free, Int64(total), now)
            }
        }
        s.diskFree = disk?.free
        s.diskTotal = disk?.total
    }

    private static func gpuUtilization() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, nil, 0)?
            .takeRetainedValue() as? [String: Any]
        return (stats?["Device Utilization %"] as? NSNumber).map { $0.doubleValue / 100 }
    }

    private static func battery() -> Battery? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Double, let max = d[kIOPSMaxCapacityKey] as? Double, max > 0
            else { continue }
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let minutes = d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int
            return Battery(level: current / max, isCharging: charging,
                           isPluggedIn: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                           minutesRemaining: minutes.flatMap { $0 > 0 ? $0 : nil })
        }
        return nil
    }

    private static func sysctl<T>(_ name: String, _ type: T.Type) -> T? {
        var size = MemoryLayout<T>.size
        let p = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { p.deallocate() }
        return sysctlbyname(name, p, &size, nil, 0) == 0 ? p.pointee : nil
    }
}
