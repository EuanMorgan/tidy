import Foundation

public enum Housekeeping {
    public static let lowSpace: Int64 = 20_000_000_000

    public enum Trigger: Equatable, Sendable {
        case daily
        case lowSpace
    }

    /// What the home screen offers and the scheduled clean draws from. Worktrees, simulators, large files and
    /// duplicates stay in their own modules, because each needs a person to look.
    public static func scan(_ locations: Locations, reporter: ScanReporter, downloadsWait: TimeInterval = 5) async -> [CleanupGroup] {
        let otherCategories = (JunkScanner.systemCategories + JunkScanner.developerCategories).filter { $0 != "downloads" }
        let junk = JunkScanner.scan(locations, categories: otherCategories, reporter: reporter) + JunkScanner.scanTrash(locations, reporter: reporter)
        // Until the user answers macOS's prompt about the Downloads folder, reading it blocks. At login nobody is
        // there to answer, so the rest of the scan doesn't wait for it.
        let downloads = await unlessItBlocks(for: downloadsWait) { JunkScanner.scan(locations, categories: ["downloads"], reporter: reporter) } ?? []
        return await DeveloperScanner.scanBuildFolders(locations, reporter: reporter) + junk + downloads
    }

    static func unlessItBlocks<Value: Sendable>(for wait: TimeInterval, _ work: @escaping @Sendable () -> Value) async -> Value? {
        let first = FirstAnswer<Value?>()
        return await withCheckedContinuation { continuation in
            first.continuation = continuation
            Thread.detachNewThread { first.give(work()) }
            DispatchQueue.global().asyncAfter(deadline: .now() + wait) {
                first.give(nil)
            }
        }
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

private final class FirstAnswer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<Value, Never>?

    func give(_ value: Value) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: value)
    }
}
