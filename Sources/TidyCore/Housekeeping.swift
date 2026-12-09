import Foundation

public enum Housekeeping {
    public static let lowSpace: Int64 = 20_000_000_000

    public enum Trigger: Equatable, Sendable {
        case daily
        case lowSpace
    }

    /// What the home screen offers and the scheduled clean draws from. Worktrees, simulators, large files and
    /// duplicates stay in their own modules, because each needs a person to look.
    public static func scan(_ locations: Locations, reporter: ScanReporter) async -> [CleanupGroup] {
        let junk = JunkScanner.scanEverything(locations, reporter: reporter) + JunkScanner.scanTrash(locations, reporter: reporter)
        return await DeveloperScanner.scanBuildFolders(locations, reporter: reporter) + junk
    }

    /// Anything changed in the last day may belong to an app or build that is running right now, so it waits.
    public static func automaticSelection(_ groups: [CleanupGroup], now: Date = .now) -> Set<URL> {
        let dayAgo = now.addingTimeInterval(-86_400)
        return Set(groups.flatMap(\.items).filter { $0.isAutomatic && $0.isRecommended && ($0.date ?? now) < dayAgo }.map(\.url))
    }

    /// Low space cleans at most hourly, so a disk that stays full isn't scanned over and over.
    public static func due(now: Date, lastClean: Date?, freeBytes: Int64, idleSeconds: TimeInterval, onPower: Bool) -> Trigger? {
        let sinceLast = lastClean.map { now.timeIntervalSince($0) } ?? .infinity
        if freeBytes < lowSpace, sinceLast >= 3_600 { return .lowSpace }
        if sinceLast >= 86_400, idleSeconds >= 300, onPower { return .daily }
        return nil
    }
}

/// Fires once when a condition has held for `duration`, then stays quiet until the condition clears.
public struct SustainedCondition: Sendable {
    public let duration: TimeInterval
    private var since: Date?
    private var fired = false

    public init(duration: TimeInterval) {
        self.duration = duration
    }

    public mutating func update(_ holds: Bool, at now: Date) -> Bool {
        guard holds else {
            since = nil
            fired = false
            return false
        }
        let start = since ?? now
        since = start
        guard !fired, now.timeIntervalSince(start) >= duration else { return false }
        fired = true
        return true
    }
}
