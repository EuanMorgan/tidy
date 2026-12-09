import Foundation
import Synchronization

/// Where Tidy looks. The home folder can point at a fixture folder so scans and cleans can be tried without touching real files.
public struct Locations: Sendable {
    public let home: URL
    public let applicationFolders: [URL]

    public init(home: URL, applicationFolders: [URL]) {
        self.home = home.standardizedFileURL
        self.applicationFolders = applicationFolders.map(\.standardizedFileURL)
    }

    public static func current(homeOverride: String?) -> Locations {
        if let homeOverride, !homeOverride.isEmpty {
            let home = URL(fileURLWithPath: (homeOverride as NSString).expandingTildeInPath)
            return Locations(home: home, applicationFolders: [home.appending(path: "Applications")])
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Locations(home: home, applicationFolders: [URL(fileURLWithPath: "/Applications"), home.appending(path: "Applications")])
    }

    /// False for a fixture home. Scans of things outside the home folder, such as simulators, only run for the real one.
    public var isRealHome: Bool {
        home.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    public func inHome(_ relativePath: String) -> URL {
        home.appending(path: relativePath)
    }
}

public enum Disposal: Sendable {
    /// For data that rebuilds itself, such as caches and logs. Space is freed straight away.
    case delete
    /// For the user's own files, so a mistake can be undone from the Trash.
    case moveToTrash
    /// `git worktree remove`, which refuses a worktree with uncommitted changes.
    case removeGitWorktree
    /// `xcrun simctl delete`, for simulators whose runtime is gone.
    case deleteSimulator
}

public struct CleanupItem: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let size: Int64
    public let date: Date?
    /// A short status line, such as a worktree's branch.
    public let note: String?
    public let isRecommended: Bool
    /// Data that rebuilds itself exactly, which the scheduled clean may remove when it is also ticked and untouched for a day.
    public let isAutomatic: Bool

    public init(url: URL, name: String? = nil, size: Int64, date: Date? = nil, note: String? = nil, isRecommended: Bool, isAutomatic: Bool = false) {
        self.url = url
        self.name = name ?? url.lastPathComponent
        self.size = size
        self.date = date
        self.note = note
        self.isRecommended = isRecommended
        self.isAutomatic = isAutomatic
    }
}

public struct CleanupGroup: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let summary: String
    public let symbol: String
    public let disposal: Disposal
    public let items: [CleanupItem]
    /// Set for a set of duplicates, where at least one copy has to stay.
    public let keepsOne: Bool

    public init(id: String, title: String, summary: String, symbol: String, disposal: Disposal, items: [CleanupItem], keepsOne: Bool = false) {
        self.id = id
        self.title = title
        self.summary = summary
        self.symbol = symbol
        self.disposal = disposal
        self.keepsOne = keepsOne
        self.items = keepsOne ? items : items.sorted { $0.size > $1.size }
    }

    public var size: Int64 { items.reduce(0) { $0 + $1.size } }

    /// What ticking the whole group selects. A duplicate set never includes its kept copy.
    public var groupSelection: [CleanupItem] {
        keepsOne ? items.filter(\.isRecommended) : items
    }

    /// The ticked items to remove. A duplicate set is skipped entirely unless an unticked copy still exists on disk,
    /// so a selection can never remove every copy.
    public func itemsToRemove(_ selection: Set<URL>) -> [CleanupItem] {
        let ticked = items.filter { selection.contains($0.url) }
        guard keepsOne else { return ticked }
        let keptCopyExists = items.contains { !selection.contains($0.url) && FileManager.default.fileExists(atPath: $0.url.path) }
        return keptCopyExists ? ticked : []
    }
}

/// Shared between a scan running in the background and the UI that polls it.
public final class ScanReporter: Sendable {
    public struct Snapshot: Sendable {
        public var filesVisited = 0
        public var bytesFound: Int64 = 0
        public var currentPath = ""

        public init() {}
    }

    private let state = Mutex(Snapshot())

    public init() {}

    public var snapshot: Snapshot { state.withLock { $0 } }

    public func visited(_ path: String) {
        state.withLock { snapshot in
            snapshot.filesVisited += 1
            if snapshot.filesVisited % 512 == 1 { snapshot.currentPath = path }
        }
    }

    /// For a walk that reads a whole folder at once.
    public func visited(_ files: Int, in folder: String) {
        state.withLock { snapshot in
            snapshot.filesVisited += files
            snapshot.currentPath = folder
        }
    }

    public func found(_ bytes: Int64) {
        state.withLock { $0.bytesFound += bytes }
    }
}

extension Array where Element == CleanupItem {
    /// The items not inside another item in the list. A worktree and the node_modules inside it count once,
    /// and removing the worktree takes the node_modules with it.
    public func outermost() -> [CleanupItem] {
        let paths = Set(map { $0.url.standardizedFileURL.path })
        return filter { item in
            var ancestor = item.url.standardizedFileURL.deletingLastPathComponent()
            while ancestor.path != "/" {
                if paths.contains(ancestor.path) { return false }
                ancestor = ancestor.deletingLastPathComponent()
            }
            return true
        }
    }
}
