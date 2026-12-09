import Darwin
import Foundation
import IOKit

public struct HealthReading: Sendable {
    public struct Battery: Sendable {
        public let percent: Int
        public let isCharging: Bool
        public let isPluggedIn: Bool
        public let cycleCount: Int
        /// Full charge capacity as a share of what the battery held when new.
        public let health: Double
    }

    public enum MemoryPressure: Sendable {
        case normal, warning, critical
    }

    public var cpuUsage: Double = 0
    public var memoryUsed: Int64 = 0
    public var memoryTotal: Int64 = Int64(ProcessInfo.processInfo.physicalMemory)
    public var memoryPressure: MemoryPressure = .normal
    public var diskTotal: Int64 = 0
    public var diskFree: Int64 = 0
    public var battery: Battery?
    public var uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    public var thermalState: ProcessInfo.ThermalState = .nominal

    public var diskUsed: Int64 { diskTotal - diskFree }

    public init() {}
}

/// Reads CPU, memory, disk, battery and uptime. CPU usage is measured between two calls, so keep one sampler and call it on a timer.
public final class HealthSampler {
    private var previousTicks: (busy: UInt64, total: UInt64)?

    public init() {}

    public func sample() -> HealthReading {
        var reading = HealthReading()
        reading.cpuUsage = cpuUsage()
        (reading.memoryUsed, reading.memoryPressure) = memory()
        (reading.diskTotal, reading.diskFree) = disk()
        reading.battery = Self.battery()
        reading.thermalState = ProcessInfo.processInfo.thermalState
        return reading
    }

    private func cpuUsage() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1), idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let ticks = (busy: user + system + nice, total: user + system + idle + nice)
        defer { previousTicks = ticks }
        guard let previous = previousTicks, ticks.total > previous.total else { return 0 }
        return Double(ticks.busy - previous.busy) / Double(ticks.total - previous.total)
    }

    private func memory() -> (Int64, HealthReading.MemoryPressure) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        let pageSize = Int64(getpagesize())
        // Matches Activity Monitor's "Memory Used": app memory plus wired plus compressed.
        let used = result == KERN_SUCCESS
            ? (Int64(stats.internal_page_count) - Int64(stats.purgeable_count) + Int64(stats.wire_count) + Int64(stats.compressor_page_count)) * pageSize
            : 0

        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        let pressure: HealthReading.MemoryPressure = switch level {
        case 4: .critical
        case 2: .warning
        default: .normal
        }
        return (used, pressure)
    }

    private func disk() -> (Int64, Int64) {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        return (Int64(values?.volumeTotalCapacity ?? 0), values?.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    private static func battery() -> HealthReading.Battery? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = unmanaged?.takeRetainedValue() as? [String: Any],
              properties["BatteryInstalled"] as? Bool ?? true else { return nil }
        // Recent macOS versions keep the capacity figures inside BatteryData rather than at the top level.
        let data = properties["BatteryData"] as? [String: Any] ?? [:]
        func number(_ key: String) -> Int { properties[key] as? Int ?? data[key] as? Int ?? 0 }
        let design = number("DesignCapacity")
        // System Settings' "Maximum Capacity" is the nominal charge capacity against the design capacity.
        let maximum = number("NominalChargeCapacity") > 0 ? number("NominalChargeCapacity") : number("AppleRawMaxCapacity")
        return HealthReading.Battery(
            percent: properties["CurrentCapacity"] as? Int ?? 0,
            isCharging: properties["IsCharging"] as? Bool ?? false,
            isPluggedIn: properties["ExternalConnected"] as? Bool ?? false,
            cycleCount: properties["CycleCount"] as? Int ?? 0,
            health: design > 0 ? min(1, Double(maximum) / Double(design)) : 1
        )
    }
}

public enum FullDiskAccess {
    /// macOS has no API to ask. Reading the privacy database is the standard test, because only Full Disk Access allows it.
    public static var isGranted: Bool {
        let path = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/com.apple.TCC/TCC.db").path
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }
}
