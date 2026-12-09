import Foundation

public struct DisposalReport: Sendable {
    public struct Failure: Sendable, Identifiable {
        public var id: URL { url }
        public let url: URL
        public let reason: String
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

    public func dispose(_ items: [CleanupItem], as disposal: Disposal) -> DisposalReport {
        var report = DisposalReport()
        let policy = SafetyPolicy(locations: locations)
        for item in items {
            if let refusal = policy.refusal(for: item.url) {
                report.failures.append(.init(url: item.url, reason: refusal))
                continue
            }
            do {
                switch disposal {
                case .delete:
                    try FileManager.default.removeItem(at: item.url)
                    report.freedBytes += item.size
                case .moveToTrash:
                    try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                    report.trashedBytes += item.size
                case .removeGitWorktree:
                    try Self.removeWorktree(item.url)
                    report.freedBytes += item.size
                case .deleteSimulator:
                    try Command.run("/usr/bin/xcrun", ["simctl", "delete", item.url.lastPathComponent])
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

    /// A worktree whose folder is gone is listed by its record in `<repo>/.git/worktrees`, which `prune` clears.
    private static func removeWorktree(_ url: URL) throws {
        let path = url.path
        if let marker = path.range(of: "/.git/worktrees/") {
            try Command.git(["-C", String(path[..<marker.lowerBound]), "worktree", "prune"])
            if FileManager.default.fileExists(atPath: path) {
                throw Command.Failure(message: "Git kept this record. Run git worktree prune in the repo to see why.")
            }
            return
        }
        guard let admin = DeveloperScanner.adminDir(forWorktreeGitFile: url.appending(path: ".git")),
              let marker = admin.path.range(of: "/.git/worktrees/") else {
            throw Command.Failure(message: "This folder isn't a git worktree.")
        }
        try Command.git(["-C", String(admin.path[..<marker.lowerBound]), "worktree", "remove", path])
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
        // A symlinked folder on the way, such as ~/.npm pointing at another disk, must not lead the removal out of home.
        let resolvedParent = url.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath().path
        let resolvedHome = locations.home.resolvingSymlinksInPath().path
        guard resolvedParent == resolvedHome || isInside(resolvedParent, resolvedHome) else {
            return "This is reached through a link that leads outside your home folder, so Tidy leaves it alone."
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
