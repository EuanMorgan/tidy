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
        /// Watts flowing out of the battery: positive while draining, negative while charging.
        public let powerDraw: Double?
        /// Minutes until full while charging, or until empty while on battery. Nil while the battery is still estimating, or when plugged in and not charging.
        public let minutesLeft: Int?
    }

    public struct ProcessUsage: Sendable, Identifiable {
        public let pid: Int32
        public let name: String
        /// Share of one core, so 1.5 means 150%.
        public let cpu: Double
        /// Physical footprint in bytes, the figure Activity Monitor shows as Memory.
        public let memory: Int64

        public var id: Int32 { pid }
    }

    /// Degrees Celsius. A sensor this Mac doesn't have stays nil.
    public struct Thermals: Sendable {
        public struct Fan: Sendable {
            public let rpm: Double
            public let minimum: Double
            public let maximum: Double
        }

        public let cpu: Double?
        public let gpu: Double?
        public let battery: Double?
        public let ssd: Double?
        public let fans: [Fan]
    }

    public enum MemoryPressure: Sendable {
        case normal, warning, critical
    }

    public var cpuUsage: Double = 0
    public var cpuPerCore: [Double] = []
    /// The five busiest of the user's own processes, busiest first.
    public var topProcesses: [ProcessUsage] = []
    public var gpuUsage: Double?
    public var memoryUsed: Int64 = 0
    public var memoryTotal: Int64 = Int64(ProcessInfo.processInfo.physicalMemory)
    public var memoryPressure: MemoryPressure = .normal
    public var swapUsed: Int64 = 0
    public var diskTotal: Int64 = 0
    public var diskFree: Int64 = 0
    /// Bytes per second across every disk, including disk images.
    public var diskReadRate: Double = 0
    public var diskWriteRate: Double = 0
    /// Bytes per second across the Wi-Fi and Ethernet interfaces.
    public var networkInRate: Double = 0
    public var networkOutRate: Double = 0
    public var battery: Battery?
    public var uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    public var thermalState: ProcessInfo.ThermalState = .nominal
    public var thermals: Thermals?

    public var diskUsed: Int64 { diskTotal - diskFree }

    public init() {}
}

/// Reads every health figure. Loads and rates are measured between two calls, so keep one sampler and call it on a timer; the first call reports them as zero.
public final class HealthSampler {
    private var previousCoreTicks: [CoreTicks] = []
    private var processes = ProcessSampler()
    private var diskRead = CounterDeltas<UInt64>()
    private var diskWritten = CounterDeltas<UInt64>()
    private var networkIn = CounterDeltas<String>()
    private var networkOut = CounterDeltas<String>()
    private var lastSample = ContinuousClock.now
    private var samplesTaken = 0
    private let smc = SMC()
    private var thermals: HealthReading.Thermals?

    public init() {}

    public func sample() -> HealthReading {
        let now = ContinuousClock.now
        let elapsed = now - lastSample
        lastSample = now

        var reading = HealthReading()
        (reading.cpuUsage, reading.cpuPerCore) = cpuLoad()
        reading.topProcesses = processes.busiest(5, over: elapsed)
        reading.gpuUsage = Self.gpuUsage()
        (reading.memoryUsed, reading.memoryPressure) = memory()
        reading.swapUsed = Self.swapUsed()
        (reading.diskTotal, reading.diskFree) = disk()
        let diskTraffic = Self.diskBytes()
        reading.diskReadRate = Self.rate(diskRead.next(diskTraffic.read), over: elapsed)
        reading.diskWriteRate = Self.rate(diskWritten.next(diskTraffic.written), over: elapsed)
        let networkTraffic = Self.networkBytes()
        reading.networkInRate = Self.rate(networkIn.next(networkTraffic.received), over: elapsed)
        reading.networkOutRate = Self.rate(networkOut.next(networkTraffic.sent), over: elapsed)
        reading.battery = Self.battery()
        reading.thermalState = ProcessInfo.processInfo.thermalState
        // Each SMC read takes about 0.2 ms and temperatures move slowly, so they refresh every third sample to keep one sample under 10 ms.
        if samplesTaken % 3 == 0 { thermals = smc?.thermals() }
        samplesTaken += 1
        reading.thermals = thermals
        return reading
    }

    private static func rate<Key>(_ deltas: [Key: UInt64], over elapsed: Duration) -> Double {
        let seconds = elapsed / .seconds(1)
        return seconds > 0 ? Double(deltas.values.reduce(0, +)) / seconds : 0
    }

    private func cpuLoad() -> (overall: Double, perCore: [Double]) {
        var processorCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &processorCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return (0, []) }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        let ticks = (0..<Int(processorCount)).map { core in
            let base = core * Int(CPU_STATE_MAX)
            func state(_ index: Int32) -> UInt32 { UInt32(bitPattern: info[base + Int(index)]) }
            return CoreTicks(busy: state(CPU_STATE_USER) &+ state(CPU_STATE_SYSTEM) &+ state(CPU_STATE_NICE), idle: state(CPU_STATE_IDLE))
        }
        defer { previousCoreTicks = ticks }
        guard previousCoreTicks.count == ticks.count else { return (0, []) }
        return CoreTicks.load(from: previousCoreTicks, to: ticks)
    }

    private static func gpuUsage() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
            if let percent = statistics?["Device Utilization %"] as? Int { return Double(percent) / 100 }
        }
        return nil
    }

    private static func swapUsed() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? Int64(usage.xsu_used) : 0
    }

    /// Byte counters keyed by registry entry, so an ejected disk drops out instead of looking like a reset.
    private static func diskBytes() -> (read: [UInt64: UInt64], written: [UInt64: UInt64]) {
        var read: [UInt64: UInt64] = [:], written: [UInt64: UInt64] = [:]
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return ([:], [:]) }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &id)
            guard let statistics = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else { continue }
            read[id] = (statistics["Bytes (Read)"] as? NSNumber)?.uint64Value
            written[id] = (statistics["Bytes (Write)"] as? NSNumber)?.uint64Value
        }
        return (read, written)
    }

    /// Uses the routing sysctl rather than getifaddrs because getifaddrs only has 32-bit byte counters, which wrap every 4 GB.
    private static func networkBytes() -> (received: [String: UInt64], sent: [String: UInt64]) {
        var received: [String: UInt64] = [:], sent: [String: UInt64] = [:]
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, u_int(mib.count), nil, &length, nil, 0) == 0 else { return ([:], [:]) }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0 else { return ([:], [:]) }
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                defer { offset += Int(header.ifm_msglen) }
                guard header.ifm_msglen > 0 else { offset = length; return }
                guard Int32(header.ifm_type) == RTM_IFINFO2 else { continue }
                let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                let address = offset + MemoryLayout<if_msghdr2>.size
                let link = raw.loadUnaligned(fromByteOffset: address, as: sockaddr_dl.self)
                let nameStart = address + MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
                let name = String(decoding: raw[nameStart..<nameStart + Int(link.sdl_nlen)], as: UTF8.self)
                // The en interfaces are the physical Wi-Fi and Ethernet ports. VPN tunnels and bridges carry traffic those ports already count.
                guard name.hasPrefix("en") else { continue }
                received[name] = message.ifm_data.ifi_ibytes
                sent[name] = message.ifm_data.ifi_obytes
            }
        }
        return (received, sent)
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
        let isCharging = properties["IsCharging"] as? Bool ?? false
        let isPluggedIn = properties["ExternalConnected"] as? Bool ?? false
        // InstantAmperage is signed milliamps, negative while draining; ioreg shows it as a huge unsigned number.
        let milliamps = (properties["InstantAmperage"] as? NSNumber)?.int64Value
        let millivolts = properties["Voltage"] as? Int
        let minutes = isCharging ? number("AvgTimeToFull") : isPluggedIn ? nil : number("AvgTimeToEmpty")
        return HealthReading.Battery(
            percent: properties["CurrentCapacity"] as? Int ?? 0,
            isCharging: isCharging,
            isPluggedIn: isPluggedIn,
            cycleCount: properties["CycleCount"] as? Int ?? 0,
            health: design > 0 ? min(1, Double(maximum) / Double(design)) : 1,
            powerDraw: milliamps.flatMap { amps in millivolts.map { Double($0) * Double(-amps) / 1_000_000 } },
            // 65535 means the battery is still estimating.
            minutesLeft: minutes.flatMap { (1..<65535).contains($0) ? $0 : nil }
        )
    }
}

/// One core's scheduler ticks. The kernel's counters are 32-bit and wrap, so differences use wrapping subtraction.
struct CoreTicks {
    var busy: UInt32
    var idle: UInt32

    static func load(from previous: [CoreTicks], to current: [CoreTicks]) -> (overall: Double, perCore: [Double]) {
        let deltas = zip(previous, current).map { (busy: UInt64($1.busy &- $0.busy), idle: UInt64($1.idle &- $0.idle)) }
        func share(_ busy: UInt64, _ idle: UInt64) -> Double { busy + idle > 0 ? Double(busy) / Double(busy + idle) : 0 }
        let busy = deltas.reduce(0) { $0 + $1.busy }, idle = deltas.reduce(0) { $0 + $1.idle }
        return (share(busy, idle), deltas.map { share($0.busy, $0.idle) })
    }
}

/// Turns cumulative counters into growth since the previous call.
struct CounterDeltas<Key: Hashable> {
    private var previous: [Key: UInt64] = [:]

    /// A key seen for the first time has nothing to compare with, so it is left out. A counter that went backwards was reset, so its whole current value is new growth.
    mutating func next(_ current: [Key: UInt64]) -> [Key: UInt64] {
        defer { previous = current }
        return current.reduce(into: [:]) { deltas, entry in
            guard let before = previous[entry.key] else { return }
            deltas[entry.key] = entry.value >= before ? entry.value - before : entry.value
        }
    }
}

public enum FullDiskAccess {
    /// macOS has no API to ask, so this tries folders that only Full Disk Access opens. The privacy database in the
    /// home folder, which is the usual test, doesn't exist on macOS 27.
    public static var isGranted: Bool {
        let folders = ["/Library/Application Support/com.apple.TCC", FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Safari").path]
        return folders.contains { folder in
            let descriptor = open(folder, O_RDONLY | O_DIRECTORY)
            guard descriptor >= 0 else { return false }
            close(descriptor)
            return true
        }
    }
}
