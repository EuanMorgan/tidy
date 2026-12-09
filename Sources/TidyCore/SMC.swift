import IOKit

/// Reads the System Management Controller through the AppleSMC user client. Reads need no admin rights; Tidy never writes.
final class SMC {
    private let connection: io_connect_t

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        self.connection = connection
    }

    deinit { IOServiceClose(connection) }

    func value(_ key: String) -> Double? {
        var request = KeyData(key: key)
        request.command = Command.readKeyInfo
        guard let info = call(request)?.info else { return nil }
        request.info = info
        request.command = Command.readBytes
        guard let response = call(request),
              let type = DataType(rawValue: Self.string(fromFourCC: info.dataType)) else { return nil }
        let bytes = withUnsafeBytes(of: response.bytes) { Array($0.prefix(Int(info.dataSize))) }
        return type.decode(bytes)
    }

    func thermals() -> HealthReading.Thermals {
        HealthReading.Thermals(
            cpu: hottest(of: SensorKeys.cpu),
            gpu: hottest(of: SensorKeys.gpu),
            battery: hottest(of: SensorKeys.battery),
            ssd: hottest(of: SensorKeys.ssd),
            fans: fans()
        )
    }

    private func hottest(of keys: [String]) -> Double? {
        keys.compactMap(value).max()
    }

    private func fans() -> [HealthReading.Thermals.Fan] {
        guard let count = value("FNum") else { return [] }
        return (0..<Int(count)).compactMap { index in
            guard let rpm = value("F\(index)Ac"), let minimum = value("F\(index)Mn"), let maximum = value("F\(index)Mx") else { return nil }
            return HealthReading.Thermals.Fan(rpm: rpm, minimum: minimum, maximum: maximum)
        }
    }

    private func call(_ input: KeyData) -> KeyData? {
        var input = input
        var output = KeyData()
        var size = MemoryLayout<KeyData>.size
        let result = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<KeyData>.size, &output, &size)
        guard result == KERN_SUCCESS, output.result == 0 else { return nil }
        return output
    }

    static func string(fromFourCC code: UInt32) -> String {
        String(decoding: withUnsafeBytes(of: code.bigEndian, Array.init), as: UTF8.self)
    }
}

/// Matched to sensors on an M4 MacBook Pro (Mac16,1) by watching which keys rose under a CPU burn and under a Metal burn. Other models may lack them, which leaves that temperature nil.
/// Each SMC read costs about 0.2 ms, so these are short lists rather than every die sensor.
private enum SensorKeys {
    /// The SMC's own maximum over the CPU die sensors. It matched the hottest P-core key at idle and under load, and E-cores never ran hotter.
    static let cpu = ["TCMz"]
    /// GPU die sensors come in pairs a steady 5 °C apart; these are the warmer of each pair.
    static let gpu = ["Tg0D", "Tg0H", "Tg0L", "Tg0P", "Tg0V", "Tg0Y", "Tg0e", "Tg0k", "Tg0n"]
    static let battery = ["TB0T"]
    /// The NAND maximum. It sits within 2 °C of IOHID's "NAND CH0 temp".
    static let ssd = ["TH0x"]
}

extension SMC {
    enum DataType: String {
        case flt = "flt "
        case fpe2
        case sp78
        case ui8 = "ui8 "
        case ui16
        case ui32

        /// Apple silicon stores `flt` little-endian; the integer and fixed-point types stay big-endian as on Intel.
        func decode(_ bytes: [UInt8]) -> Double? {
            guard bytes.count == size else { return nil }
            let bigEndian = bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            switch self {
            case .flt: return Double(Float(bitPattern: bigEndian.byteSwapped))
            case .fpe2: return Double(bigEndian) / 4
            case .sp78: return Double(Int16(bitPattern: UInt16(bigEndian))) / 256
            case .ui8, .ui16, .ui32: return Double(bigEndian)
            }
        }

        private var size: Int {
            switch self {
            case .flt, .ui32: 4
            case .fpe2, .sp78, .ui16: 2
            case .ui8: 1
            }
        }
    }

    private enum Command {
        static let readBytes: UInt8 = 5
        static let readKeyInfo: UInt8 = 9
    }

    /// Mirrors the kernel's 80-byte SMCParamStruct.
    struct KeyData {
        struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0, release: UInt16 = 0 }
        struct PowerLimit { var version: UInt16 = 0, length: UInt16 = 0, cpu: UInt32 = 0, gpu: UInt32 = 0, memory: UInt32 = 0 }
        struct KeyInfo {
            var dataSize: UInt32 = 0
            var dataType: UInt32 = 0
            var attributes: UInt8 = 0
            /// C leaves these three bytes as padding. Without them Swift packs the next field into them and the kernel rejects the struct.
            var padding: (UInt8, UInt8, UInt8) = (0, 0, 0)
        }

        var key: UInt32 = 0
        var version = Version()
        var powerLimit = PowerLimit()
        var info = KeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
            = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

        init() {}

        init(key: String) {
            self.key = key.utf8.reduce(0) { $0 << 8 | UInt32($1) }
        }
    }
}
