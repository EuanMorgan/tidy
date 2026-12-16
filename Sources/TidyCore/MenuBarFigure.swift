public enum MenuBarFigure: String, CaseIterable, Identifiable, Sendable {
    case freeSpace, cpu, memory, temperature, network

    public var id: Self { self }

    public static let optional: [MenuBarFigure] = [.memory, .temperature, .network]
    public static let defaultChoice = "memory,temperature"

    public static func chosen(_ stored: String) -> [MenuBarFigure] {
        stored.split(separator: ",").compactMap { MenuBarFigure(rawValue: String($0)) }
    }

    /// Free space is only worth the room in the menu bar when it is running out.
    public static func shown(freeBytes: Int64, chosen: [MenuBarFigure]) -> [MenuBarFigure] {
        (freeBytes < Housekeeping.lowSpace ? [.freeSpace] : []) + [.cpu] + optional.filter(chosen.contains)
    }
}
