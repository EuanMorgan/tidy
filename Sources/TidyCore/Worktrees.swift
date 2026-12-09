import Foundation

/// A linked git worktree, read from its record in `<repo>/.git/worktrees/<name>`.
struct WorktreeRecord {
    let adminDir: URL
    let repo: URL
    let checkout: URL

    /// The record's `gitdir` file holds the path of the checkout's `.git` file, absolute or relative to the record.
    static func load(adminDir: URL) -> WorktreeRecord? {
        guard adminDir.deletingLastPathComponent().lastPathComponent == "worktrees",
              let text = try? String(contentsOf: adminDir.appending(path: "gitdir"), encoding: .utf8) else { return nil }
        let gitFile = URL(fileURLWithPath: text.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: adminDir.appending(path: "gitdir")).standardizedFileURL
        guard gitFile.lastPathComponent == ".git" else { return nil }
        let repo = adminDir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return WorktreeRecord(adminDir: adminDir, repo: repo, checkout: gitFile.deletingLastPathComponent())
    }

    /// The record for a checkout folder, only if git's record points back at that same folder.
    static func forCheckout(_ checkout: URL) -> WorktreeRecord? {
        guard let admin = DeveloperScanner.adminDir(forWorktreeGitFile: checkout.appending(path: ".git")),
              let record = load(adminDir: admin),
              record.checkout.resolvingSymlinksInPath().path == checkout.resolvingSymlinksInPath().path else { return nil }
        return record
    }

    var isMissing: Bool { !FileManager.default.fileExists(atPath: checkout.path) }

    var branch: String? {
        let head = (try? String(contentsOf: adminDir.appending(path: "HEAD"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return head.hasPrefix("ref: refs/heads/") ? String(head.dropFirst("ref: refs/heads/".count)) : nil
    }
}

/// Something that removing a worktree would lose.
enum WorktreeBlocker: Equatable {
    case locked
    case commitOnNoBranch
    case folderIsLink
    case uncommittedChanges
    case skippedChangeTracking
    case submodules
    case uncheckable
    /// Ignored files that aren't rebuildable, such as `.env`. The only blocker Tidy works around, by moving the checkout to the Trash.
    case ignoredFiles([String])

    var description: String {
        switch self {
        case .locked: "locked in git"
        case .commitOnNoBranch: "its commit isn't on any branch or tag"
        case .folderIsLink: "its folder is a link to somewhere else"
        case .uncommittedChanges: "has uncommitted changes"
        case .skippedChangeTracking: "has files git is told to skip checking"
        case .submodules: "has submodules"
        case .uncheckable: "git couldn't check it"
        case .ignoredFiles(let paths): "has ignored files such as \(paths.prefix(2).joined(separator: " and ")), so it goes to the Trash"
        }
    }
}

enum WorktreeRemoval: Equatable {
    /// Nothing would be lost, so git deletes it.
    case delete
    /// Only ignored files would be lost, so the checkout goes to the Trash and git forgets it.
    case moveToTrash
    case refuse
}

/// `git worktree remove` checks for uncommitted changes but still deletes ignored files such as `.env`,
/// files marked assume-unchanged, and a detached commit's only reference. This checks for all of them.
enum WorktreeSafety {
    /// Ignored files that a tool rebuilds, so losing them costs only a rebuild or reinstall.
    static let rebuildableNames: Set<String> = [
        "node_modules", ".next", ".nuxt", ".turbo", ".svelte-kit", ".parcel-cache", ".angular", ".expo", "dist", "build", "out",
        "target", ".build", "coverage", "tmp", "log", "logs", ".cache", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache",
        ".venv", "venv", "Pods", "DerivedData", ".gradle", ".DS_Store", "packs", "packs-test", ".sass-cache", ".eslintcache",
        ".bundle", "bundle", ".yarn", ".pnpm-store", ".swiftpm", ".idea", ".vscode", "public/assets",
    ]
    static let rebuildableSuffixes = [".log", ".pyc", ".tsbuildinfo", ".swp"]

    static func removal(for blockers: [WorktreeBlocker]) -> WorktreeRemoval {
        if blockers.isEmpty { return .delete }
        if blockers.count == 1, case .ignoredFiles = blockers[0] { return .moveToTrash }
        return .refuse
    }

    static func blockers(_ record: WorktreeRecord) -> [WorktreeBlocker] {
        var blockers: [WorktreeBlocker] = []
        if FileManager.default.fileExists(atPath: record.adminDir.appending(path: "locked").path) {
            blockers.append(.locked)
        }
        if record.branch == nil, !headIsHeldByARef(record) {
            blockers.append(.commitOnNoBranch)
        }
        guard !record.isMissing else { return blockers }

        if let values = try? record.checkout.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
            return blockers + [.folderIsLink]
        }
        let path = record.checkout.path
        guard let status = try? Command.git(["-c", "status.showUntrackedFiles=all", "--no-optional-locks", "-C", path, "status", "--porcelain", "--ignore-submodules=none"]),
              let flags = try? Command.git(["--no-optional-locks", "-C", path, "ls-files", "-v"]),
              let ignored = try? Command.git(["--no-optional-locks", "-C", path, "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "--no-empty-directory"]) else {
            return blockers + [.uncheckable]
        }
        if !status.isEmpty { blockers.append(.uncommittedChanges) }
        // ls-files -v marks assume-unchanged files with a lowercase letter and skip-worktree files with S.
        if flags.split(separator: "\n").contains(where: { $0.first.map { $0.isLowercase || $0 == "S" } ?? false }) {
            blockers.append(.skippedChangeTracking)
        }
        if FileManager.default.fileExists(atPath: record.checkout.appending(path: ".gitmodules").path) {
            blockers.append(.submodules)
        }
        let precious = ignored.split(separator: "\n").map(String.init).filter { !isRebuildable($0) }
        if !precious.isEmpty { blockers.append(.ignoredFiles(precious)) }
        return blockers
    }

    static func isRebuildable(_ ignoredPath: String) -> Bool {
        let trimmed = ignoredPath.hasSuffix("/") ? String(ignoredPath.dropLast()) : ignoredPath
        let name = (trimmed as NSString).lastPathComponent
        return rebuildableNames.contains(name) || rebuildableNames.contains(trimmed) || rebuildableSuffixes.contains { name.hasSuffix($0) }
    }

    private static func headIsHeldByARef(_ record: WorktreeRecord) -> Bool {
        guard let head = try? String(contentsOf: record.adminDir.appending(path: "HEAD"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              let refs = try? Command.git(["-C", record.repo.path, "for-each-ref", "--count=1", "--contains", head, "refs/heads", "refs/tags", "refs/remotes"]) else {
            return false
        }
        return !refs.isEmpty
    }
}
