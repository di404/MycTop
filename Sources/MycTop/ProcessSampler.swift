import CSensors
import Darwin
import Foundation

/// Per-app CPU, memory and energy.
/// `ps` is setuid root, which makes it the only unprivileged source of CPU time for other users'
/// processes (WindowServer, daemons). CPU use is computed from the difference between two samples,
/// because the %cpu column of `ps` is a slowly decaying average.
final class ProcessSampler {
    private struct Previous { var cpuTime: Double; var energy: UInt64?; var comm: String; var identity: AppIdentity }
    private var previous: [pid_t: Previous] = [:]
    private var previousTime: Double?

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private let responsiblePid: ResponsibleFn? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFn.self)
    }()

    func reset() { previous = [:]; previousTime = nil }

    func sample() -> [AppUsage] {
        guard let listing = Self.runPS() else { return [] }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = previousTime.map { now - $0 }
        var next: [pid_t: Previous] = [:]
        var apps: [AppIdentity: AppUsage] = [:]

        for line in listing.split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard f.count == 4, let pid = pid_t(f[0]), let rss = UInt64(f[2]) else { continue }
            let cpuTime = Self.seconds(f[1])
            let comm = f[3].trimmingCharacters(in: .whitespaces)

            // A lower CPU time means the pid was reused by a new process.
            let old = previous[pid].flatMap { $0.cpuTime <= cpuTime && $0.comm == comm ? $0 : nil }
            let identity = old?.identity ?? identify(pid, comm: comm)

            var footprint: UInt64 = 0, energy: UInt64 = 0
            let readable = mt_process_usage(pid, &footprint, &energy)
            next[pid] = Previous(cpuTime: cpuTime, energy: readable ? energy : nil, comm: comm, identity: identity)

            var app = apps[identity] ?? AppUsage(identity: identity)
            app.pids.append(pid)
            app.memory += readable ? footprint : rss * 1024
            if let elapsed, elapsed > 0 {
                app.cpu += (cpuTime - (old?.cpuTime ?? 0)) / elapsed
                if readable {
                    let base = old?.energy ?? 0
                    app.watts = (app.watts ?? 0) + (energy >= base ? Double(energy - base) / 1e9 / elapsed : 0)
                }
            }
            apps[identity] = app
        }
        previous = next
        previousTime = now
        return Array(apps.values)
    }

    private static func runPS() -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Axo", "pid=,time=,rss=,ucomm="]
        process.environment = ["LC_ALL": "C"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// "[[dd-]hh:]mm:ss.cc"
    private static func seconds(_ text: Substring) -> Double {
        let dayParts = text.split(separator: "-")
        let days = dayParts.count == 2 ? Double(dayParts[0]) ?? 0 : 0
        return days * 86400 + (dayParts.last ?? "").split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, 4096) > 0 ? String(cString: buffer) : nil
    }

    private func identify(_ pid: pid_t, comm: String) -> AppIdentity {
        guard let path = Self.path(of: pid) else { return AppIdentity(path: comm, name: comm, kind: .system) }
        if let app = Self.enclosingApp(path) { return app }
        // Shared helpers such as WebKit web content belong to the app that asked for them.
        if path.contains(".xpc/"), let owner = responsiblePid?(pid), owner > 0, owner != pid,
           let ownerPath = Self.path(of: owner), let app = Self.enclosingApp(ownerPath) { return app }
        let isSystem = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
        return AppIdentity(path: path, name: Self.toolName(path), kind: isSystem ? .system : .tool)
    }

    private static func enclosingApp(_ path: String) -> AppIdentity? {
        guard let range = path.range(of: ".app/") else { return nil }
        let bundle = String(path[..<range.lowerBound]) + ".app"
        var name = FileManager.default.displayName(atPath: bundle)
        if name.hasSuffix(".app") { name.removeLast(4) }
        return AppIdentity(path: bundle, name: name, kind: .app)
    }

    /// Some tools install as ".../claude/versions/2.1.0"; use the folder name instead of the version.
    private static func toolName(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        let meaningful = parts.last { part in
            !["versions", "bin", "current"].contains(part.lowercased()) && part.contains { $0.isLetter }
        }
        guard let last = parts.last else { return path }
        return last.contains(where: \.isLetter) ? last : (meaningful ?? last)
    }
}
