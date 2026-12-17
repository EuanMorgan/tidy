import Synchronization
import Foundation

public struct DisposalReport: Sendable {
    public struct Failure: Sendable, Identifiable {
        public var id: URL { url }
        public let url: URL
        public let reason: String

        public init(url: URL, reason: String) {
            self.url = url
            self.reason = reason
        }
    }

    /// Bytes deleted outright, which are free straight away.
    public var freedBytes: Int64 = 0
    /// Bytes moved to the Trash, which stay in use until the Trash is emptied.
    public var trashedBytes: Int64 = 0
    public var removed: [URL] = []
    public var failures: [Failure] = []

    public init() {}

    public mutating func merge(_ other: DisposalReport) {
        freedBytes += other.freedBytes
        trashedBytes += other.trashedBytes
        removed += other.removed
        failures += other.failures
    }
}

/// The only code in Tidy that removes files. Every path passes `SafetyPolicy` first.
public struct Disposer: Sendable {
    public let locations: Locations

    public init(locations: Locations) {
        self.locations = locations
    }

    /// Removes the ticked items group by group. An item inside a removed folder goes with it, and one inside a folder
    /// that failed is reported instead of being removed on its own. The reporter counts items as they finish.
    public func clean(_ groups: [CleanupGroup], selection: Set<URL>, reporter: ScanReporter? = nil) -> DisposalReport {
        Self.oneAtATime.withLock { _ in cleanNow(groups, selection: selection, reporter: reporter) }
    }

    /// How many items `clean` will work through, for showing progress against.
    public static func itemCount(_ groups: [CleanupGroup], selection: Set<URL>) -> Int {
        groups.flatMap { $0.itemsToRemove(selection) }.outermost().count
    }

    /// The scheduled clean and a Tidy up click can land together. Running them in turn means the second one finds
    /// what the first removed already gone.
    private static let oneAtATime = Mutex(())

    private func cleanNow(_ groups: [CleanupGroup], selection: Set<URL>, reporter: ScanReporter?) -> DisposalReport {
        let ticked = groups.flatMap { $0.itemsToRemove(selection) }
        let outermost = Set(ticked.outermost().map(\.url))
        var report = groups.reduce(into: DisposalReport()) { report, group in
            report.merge(dispose(group.itemsToRemove(selection).filter { outermost.contains($0.url) }, as: group.disposal, reporter: reporter))
        }
        let failedFolders = report.failures.map { $0.url.path + "/" }
        for item in ticked where !outermost.contains(item.url) && failedFolders.contains(where: item.url.path.hasPrefix) {
            report.failures.append(.init(url: item.url, reason: "Left in place because the folder around it wasn't removed."))
        }
        return report
    }

    public func dispose(_ items: [CleanupItem], as disposal: Disposal, reporter: ScanReporter? = nil) -> DisposalReport {
        var report = DisposalReport()
        let policy = SafetyPolicy(locations: locations)
        for item in items {
            let before = report.freedBytes + report.trashedBytes
            defer {
                reporter?.visited(1, in: item.name)
                reporter?.found(report.freedBytes + report.trashedBytes - before)
            }
            var status = stat()
            guard lstat(item.url.path, &status) == 0 else { continue }
            if let refusal = policy.refusal(for: item.url) {
                report.failures.append(.init(url: item.url, reason: refusal))
                continue
            }
            do {
                switch disposal {
                case .delete:
                    try Self.delete(item.url)
                    report.freedBytes += item.size
                case .moveToTrash:
                    try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                    report.trashedBytes += item.size
                case .removeGitWorktree:
                    switch try Self.removeWorktree(item.url) {
                    case .delete: report.freedBytes += item.size
                    case .moveToTrash: report.trashedBytes += item.size
                    case .refuse: break
                    }
                case .deleteSimulator:
                    let udid = item.url.lastPathComponent
                    guard DeveloperScanner.unavailableSimulatorIDs().contains(udid) else {
                        throw Command.Failure(message: "This simulator can run again, so Tidy left it alone.")
                    }
                    try Command.run("/usr/bin/xcrun", ["simctl", "delete", udid])
                    report.freedBytes += item.size
                }
                report.removed.append(item.url)
            } catch {
                // A folder can be partly deleted before an error, so count what actually went.
                if disposal == .delete {
                    let remaining = FileManager.default.fileExists(atPath: item.url.path) ? FileWalker.allocatedSize(of: item.url) : 0
                    report.freedBytes += max(0, item.size - remaining)
                }
                report.failures.append(.init(url: item.url, reason: Self.describe(error)))
            }
        }
        return report
    }

    /// Deletes a folder on several threads, which is between two and three times as fast as one for a folder of many small
    /// files such as node_modules. Like the walk it uses, it removes a link and never what the link points at.
    static func delete(_ url: URL) throws {
        let walk = ParallelWalk<[String]> { _, _ in [] }
        // Entries go once their folder is fully listed, since removing them mid-listing can make it skip some.
        walk.file = { node, file in node.folder.append(node.path(of: String(cString: file.name))) }
        walk.leave = { node in
            for path in node.folder { unlink(path) }
            rmdir(node.path)
        }
        _ = walk.run(url.path, [])
        // Whatever is left gets the plain removal, which also gives the reason when something can't go.
        var status = stat()
        if lstat(url.path, &status) == 0 { try FileManager.default.removeItem(at: url) }
    }

    /// Checks the worktree again right before removing it, since it may have changed since the scan.
    /// A worktree whose folder is gone is listed by its record in `<repo>/.git/worktrees`; removing it drops just that record.
    private static func removeWorktree(_ url: URL) throws -> WorktreeRemoval {
        let isRecord = url.path.contains("/.git/worktrees/")
        guard let record = isRecord ? WorktreeRecord.load(adminDir: url) : WorktreeRecord.forCheckout(url) else {
            throw Command.Failure(message: "Git doesn't list this folder as a worktree.")
        }
        let blockers = WorktreeSafety.blockers(record)
        let removal = WorktreeSafety.removal(for: blockers)
        if removal == .refuse {
            throw Command.Failure(message: "Kept because it " + blockers.map(\.description).joined(separator: ", ") + ".")
        }
        if isRecord {
            guard record.isMissing else { throw Command.Failure(message: "Its folder is back, so Tidy left the record alone.") }
            try FileManager.default.removeItem(at: record.adminDir)
            return .delete
        }
        if removal == .moveToTrash {
            try FileManager.default.trashItem(at: record.checkout, resultingItemURL: nil)
            try FileManager.default.removeItem(at: record.adminDir)
            return .moveToTrash
        }
        try Command.git(["-C", record.repo.path, "worktree", "remove", record.checkout.path])
        return .delete
    }

    private static func describe(_ error: Error) -> String {
        if let failure = error as? Command.Failure { return failure.message }
        let nsError = error as NSError
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            switch Int32(underlying.code) {
            case EPERM, EACCES: return "macOS didn't allow Tidy to remove this. It may need Full Disk Access or an administrator."
            case EBUSY: return "This is in use. Quit the app using it and try again."
            default: break
            }
        }
        if nsError.domain == NSCocoaErrorDomain, nsError.code == NSFileWriteNoPermissionError {
            return "macOS didn't allow Tidy to remove this. It may need Full Disk Access or an administrator."
        }
        return nsError.localizedDescription
    }
}

/// Refuses any path outside the places Tidy cleans, and the standard folders a person keeps their files in.
public struct SafetyPolicy: Sendable {
    let locations: Locations

    private static let protectedHomeFolders: Set<String> = Set([
        "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", ".Trash",
        "Library/Application Support", "Library/Caches", "Library/Containers", "Library/Developer", "Library/Group Containers",
        "Library/LaunchAgents", "Library/Logs", "Library/Mail", "Library/Preferences", "Library/Mobile Documents",
        "Library/CloudStorage", "Library/Keychains", "Library/Developer/Xcode", "Library/Developer/Xcode/DerivedData",
        "Library/Developer/CoreSimulator",
    ].map { $0.lowercased() })

    public func refusal(for url: URL) -> String? {
        let path = url.standardizedFileURL.path
        guard url.isFileURL, path.hasPrefix("/"), !path.contains("/../") else {
            return "Tidy only removes plain file paths."
        }
        for folder in locations.applicationFolders where isDirectChild(path, of: folder.path) || isGrandchild(path, of: folder.path) {
            return url.pathExtension == "app" ? nil : "Tidy only removes apps from the Applications folder."
        }
        let home = locations.home.path
        guard isInside(path, home) else {
            return "This is outside your home folder, so Tidy leaves it alone."
        }
        // A linked folder on the way, such as ~/.npm pointing at another disk or at Documents, could lead the
        // removal somewhere Tidy never scanned on purpose.
        let parent = url.standardizedFileURL.deletingLastPathComponent().path
        let resolvedHome = locations.home.resolvingSymlinksInPath().path
        let expectedParent = resolvedHome + parent.dropFirst(home.count)
        guard URL(fileURLWithPath: parent).resolvingSymlinksInPath().path.lowercased() == expectedParent.lowercased() else {
            return "A folder on the way to this is a link, so Tidy leaves it alone."
        }
        // APFS is usually case-insensitive, so ~/library is the same folder as ~/Library.
        let relative = String(path.dropFirst(home.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        if Self.protectedHomeFolders.contains(relative) {
            return "\(url.lastPathComponent) is a standard folder macOS relies on."
        }
        return nil
    }

    private func isInside(_ path: String, _ folder: String) -> Bool {
        path.lowercased().hasPrefix(folder.lowercased() + "/")
    }

    private func isDirectChild(_ path: String, of folder: String) -> Bool {
        (path as NSString).deletingLastPathComponent == folder
    }

    private func isGrandchild(_ path: String, of folder: String) -> Bool {
        ((path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent == folder
    }
}
