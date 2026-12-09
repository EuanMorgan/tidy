import Foundation

public struct DisposalReport: Sendable {
    public struct Failure: Sendable, Identifiable {
        public var id: URL { url }
        public let url: URL
        public let reason: String
    }

    public var freedBytes: Int64 = 0
    public var removed: [URL] = []
    public var failures: [Failure] = []

    public mutating func merge(_ other: DisposalReport) {
        freedBytes += other.freedBytes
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
                case .moveToTrash:
                    try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                }
                report.freedBytes += item.size
                report.removed.append(item.url)
            } catch {
                // A folder can be partly removed before an error, so count what actually went.
                let remaining = FileManager.default.fileExists(atPath: item.url.path) ? FileWalker.allocatedSize(of: item.url) : 0
                report.freedBytes += max(0, item.size - remaining)
                report.failures.append(.init(url: item.url, reason: Self.describe(error)))
            }
        }
        return report
    }

    private static func describe(_ error: Error) -> String {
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

    private static let protectedHomeFolders: Set<String> = [
        "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", ".Trash",
        "Library/Application Support", "Library/Caches", "Library/Containers", "Library/Developer", "Library/Group Containers",
        "Library/LaunchAgents", "Library/Logs", "Library/Mail", "Library/Preferences", "Library/Mobile Documents",
        "Library/CloudStorage", "Library/Keychains", "Library/Developer/Xcode", "Library/Developer/Xcode/DerivedData",
        "Library/Developer/CoreSimulator",
    ]

    public func refusal(for url: URL) -> String? {
        let path = url.standardizedFileURL.path
        guard url.isFileURL, path.hasPrefix("/"), !path.contains("/../") else {
            return "Tidy only removes plain file paths."
        }
        for folder in locations.applicationFolders where isDirectChild(path, of: folder.path) || isGrandchild(path, of: folder.path) {
            return url.pathExtension == "app" ? nil : "Tidy only removes apps from the Applications folder."
        }
        let home = locations.home.path
        guard path.hasPrefix(home + "/") else {
            return "This is outside your home folder, so Tidy leaves it alone."
        }
        let relative = String(path.dropFirst(home.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if Self.protectedHomeFolders.contains(relative) {
            return "\(url.lastPathComponent) is a standard folder macOS relies on."
        }
        return nil
    }

    private func isDirectChild(_ path: String, of folder: String) -> Bool {
        (path as NSString).deletingLastPathComponent == folder
    }

    private func isGrandchild(_ path: String, of folder: String) -> Bool {
        ((path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent == folder
    }
}
