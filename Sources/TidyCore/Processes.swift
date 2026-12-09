import Darwin
import Foundation

/// Ranks processes by CPU used between two calls. Without root, macOS only shares usage for the user's own processes, so system daemons and WindowServer are left out.
struct ProcessSampler {
    private struct Key: Hashable {
        let pid: Int32
        let started: UInt64
    }

    private var cpuTime = CounterDeltas<Key>()
    private let secondsPerTick: Double = {
        var timebase = mach_timebase_info()
        mach_timebase_info(&timebase)
        return Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }()

    mutating func busiest(_ limit: Int, over elapsed: Duration) -> [HealthReading.ProcessUsage] {
        var ticks: [Key: UInt64] = [:]
        var footprints: [Key: UInt64] = [:]
        for pid in Self.allPIDs() {
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard result == 0 else { continue }
            let key = Key(pid: pid, started: usage.ri_proc_start_abstime)
            ticks[key] = usage.ri_user_time + usage.ri_system_time
            footprints[key] = usage.ri_phys_footprint
        }
        let seconds = elapsed / .seconds(1)
        return cpuTime.next(ticks)
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map { key, used in
                HealthReading.ProcessUsage(
                    pid: key.pid,
                    name: Self.name(of: key.pid),
                    cpu: Double(used) * secondsPerTick / seconds,
                    memory: Int64(footprints[key] ?? 0)
                )
            }
    }

    private static func allPIDs() -> [Int32] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [Int32](repeating: 0, count: capacity)
        let count = proc_listallpids(&pids, Int32(capacity * MemoryLayout<Int32>.size))
        return Array(pids.prefix(max(0, Int(count))))
    }

    /// The innermost app bundle's name, so a helper reads "Google Chrome Helper (Renderer)" and an Electron app reads "Visual Studio Code" rather than "Electron".
    private static func name(of pid: Int32) -> String {
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLength = proc_pidpath(pid, &path, UInt32(path.count))
        guard pathLength > 0 else {
            var name = [UInt8](repeating: 0, count: 64)
            let nameLength = proc_name(pid, &name, UInt32(name.count))
            return String(decoding: name.prefix(Int(max(0, nameLength))), as: UTF8.self)
        }
        let components = String(decoding: path.prefix(Int(pathLength)), as: UTF8.self).split(separator: "/")
        if let app = components.last(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
        return String(components.last ?? "")
    }
}
