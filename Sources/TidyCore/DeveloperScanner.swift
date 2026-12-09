import Foundation

public enum DeveloperScanner {
    /// Folders in home where people usually keep code. On case-insensitive APFS "Dev" and "dev" are the same
    /// folder, so roots are de-duplicated by file identity.
    static let projectRoots = [
        "Dev", "dev", "Developer", "code", "Code", "src", "Projects", "projects", "repos", "work", "git", "GitHub",
        ".t3/worktrees", "conductor/workspaces",
    ]

    /// A folder a tool rebuilds, recognised only when the project file that makes it sits beside it.
    struct ArtifactRule {
        let groupID: String
        let folderNames: Set<String>
        let markers: [String]
        /// A file beside the folder that pins its exact contents, so a rebuild gives back the same thing. Without one
        /// the folder only goes when the user ticks it. Empty means never automatic.
        var pins: [String] = []
    }

    struct ArtifactGroup {
        let id: String
        let title: String
        let summary: String
        let symbol: String
    }

    static let artifactRules = [
        ArtifactRule(groupID: "node", folderNames: ["node_modules"], markers: ["package.json"],
                     pins: ["package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lock", "bun.lockb"]),
        ArtifactRule(groupID: "jsbuild", folderNames: [".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".angular", ".expo"], markers: ["package.json"],
                     pins: ["package.json"]),
        ArtifactRule(groupID: "rust", folderNames: ["target"], markers: ["Cargo.toml"], pins: ["Cargo.lock"]),
        ArtifactRule(groupID: "swift", folderNames: [".build"], markers: ["Package.swift"], pins: ["Package.resolved"]),
        ArtifactRule(groupID: "python", folderNames: [".venv", "venv"], markers: ["pyproject.toml", "requirements.txt", "setup.py", "Pipfile"]),
        ArtifactRule(groupID: "cocoapods", folderNames: ["Pods"], markers: ["Podfile"]),
        ArtifactRule(groupID: "gradle", folderNames: [".gradle"], markers: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]),
    ]

    static let artifactGroups = [
        ArtifactGroup(id: "node", title: "Node modules", summary: "Installed packages. Run your package manager's install to get them back.", symbol: "shippingbox"),
        ArtifactGroup(id: "jsbuild", title: "JavaScript build caches", summary: "Next.js, Nuxt, Turbo and similar caches. The next build makes them again.", symbol: "bolt"),
        ArtifactGroup(id: "rust", title: "Rust build folders", summary: "Cargo's target folders. The next cargo build makes them again.", symbol: "gearshape.2"),
        ArtifactGroup(id: "swift", title: "Swift build folders", summary: "SwiftPM .build folders. The next swift build makes them again.", symbol: "swift"),
        ArtifactGroup(id: "python", title: "Python environments", summary: "Virtual environments. Recreate them from the project's requirements.", symbol: "cube"),
        ArtifactGroup(id: "cocoapods", title: "CocoaPods", summary: "Installed pods. Run pod install to get them back.", symbol: "cube.box"),
        ArtifactGroup(id: "gradle", title: "Gradle project caches", summary: "Per-project Gradle caches. The next build makes them again.", symbol: "hammer"),
    ]

    static let idleDays: Double = 30

    public static func scan(_ locations: Locations, reporter: ScanReporter, now: Date = .now) async -> [CleanupGroup] {
        let idleCutoff = now.addingTimeInterval(-idleDays * 86_400)
        let (worktreeAdminDirs, candidates) = findCandidates(locations, reporter: reporter)

        // Sizing folders and asking git about each worktree is most of the work, so it runs on every core.
        let worktrees = await concurrentCompactMap(worktreeAdminDirs.sorted()) {
            worktreeItem(adminDir: URL(fileURLWithPath: $0), locations: locations, idleCutoff: idleCutoff, reporter: reporter)
        }
        guard !Task.isCancelled else { return [] }
        var groups: [CleanupGroup] = []
        if !worktrees.isEmpty {
            groups.append(CleanupGroup(
                id: "worktrees", title: "Git worktrees",
                summary: "Extra checkouts of your repos. Tidy removes one only when nothing would be lost. One with ignored files such as .env goes to the Trash.",
                symbol: "arrow.triangle.branch", disposal: .removeGitWorktree, items: worktrees
            ))
        }
        groups += await buildFolderGroups(candidates, locations: locations, idleCutoff: idleCutoff, reporter: reporter)
        guard !Task.isCancelled else { return [] }
        if locations.isRealHome, let simulators = unavailableSimulators(reporter: reporter) {
            groups.append(simulators)
        }
        return groups + JunkScanner.scan(locations, categories: JunkScanner.developerCategories, reporter: reporter)
    }

    /// Dependency and build folders only, for the scheduled clean, which never touches worktrees or simulators.
    public static func scanBuildFolders(_ locations: Locations, reporter: ScanReporter, now: Date = .now) async -> [CleanupGroup] {
        let candidates = findCandidates(locations, reporter: reporter).artifacts
        return await buildFolderGroups(candidates, locations: locations, idleCutoff: now.addingTimeInterval(-idleDays * 86_400), reporter: reporter)
    }

    static func buildFolderGroups(_ candidates: [ArtifactCandidate], locations: Locations, idleCutoff: Date, reporter: ScanReporter) async -> [CleanupGroup] {
        let artifacts = await concurrentCompactMap(candidates) { candidate -> (String, CleanupItem)? in
            guard isRebuildable(candidate, marker: candidate.marker) else { return nil }
            reporter.visited(candidate.folder.path)
            let size = FileWalker.allocatedSize(of: candidate.folder)
            guard size > 0 else { return nil }
            reporter.found(size)
            let active = lastActivity(of: candidate.project)
            let pinned = candidate.pins.contains { FileManager.default.fileExists(atPath: candidate.project.appending(path: $0).path) }
            return (candidate.groupID, CleanupItem(
                url: candidate.folder, name: "\(candidate.project.lastPathComponent)/\(candidate.folder.lastPathComponent)", size: size, date: active,
                note: candidate.project.path.replacingOccurrences(of: locations.home.path, with: "~"),
                isRecommended: active < idleCutoff, isAutomatic: pinned && active < idleCutoff
            ))
        }
        let artifactsByGroup = Dictionary(grouping: artifacts, by: \.0)
        return artifactGroups.compactMap { group in
            artifactsByGroup[group.id].map {
                CleanupGroup(id: group.id, title: group.title, summary: group.summary, symbol: group.symbol, disposal: .delete, items: $0.map(\.1))
            }
        }
    }

    struct ArtifactCandidate: Sendable {
        let groupID: String
        let folder: URL
        let project: URL
        let marker: String
        let pins: [String]
    }

    static func findCandidates(_ locations: Locations, reporter: ScanReporter) -> (worktreeAdminDirs: Set<String>, artifacts: [ArtifactCandidate]) {
        var worktreeAdminDirs: Set<String> = []
        var artifacts: [ArtifactCandidate] = []
        for root in existingRoots(locations) {
            FileWalker.walk(root) { event in
                guard case .enterDirectory(let entry) = event, entry.depth > 0 else {
                    if case .file(let entry) = event {
                        reporter.visited(entry.path)
                        if entry.name == ".git", let admin = adminDir(forWorktreeGitFile: entry.url) { worktreeAdminDirs.insert(admin.resolvingSymlinksInPath().path) }
                    }
                    return .proceed
                }
                if entry.name == ".git" {
                    let records = (try? FileManager.default.contentsOfDirectory(at: entry.url.appending(path: "worktrees"), includingPropertiesForKeys: nil)) ?? []
                    worktreeAdminDirs.formUnion(records.map { $0.resolvingSymlinksInPath().path })
                    return .skipDescendants
                }
                let project = entry.url.deletingLastPathComponent()
                if let rule = artifactRules.first(where: { $0.folderNames.contains(entry.name) }),
                   let marker = rule.markers.first(where: { FileManager.default.fileExists(atPath: project.appending(path: $0).path) }) {
                    artifacts.append(ArtifactCandidate(groupID: rule.groupID, folder: entry.url, project: project, marker: marker, pins: rule.pins))
                    return .skipDescendants
                }
                // Hidden folders and dependency folders without a project file beside them hold nothing Tidy cleans.
                if entry.name.hasPrefix(".") || entry.name == "node_modules" { return .skipDescendants }
                return .proceed
            }
        }
        return (worktreeAdminDirs, artifacts)
    }

    static func concurrentCompactMap<Input: Sendable, Output: Sendable>(_ inputs: [Input], _ transform: @escaping @Sendable (Input) -> Output?) async -> [Output] {
        await withTaskGroup(of: Output?.self) { group in
            for input in inputs { group.addTask { Task.isCancelled ? nil : transform(input) } }
            var outputs: [Output] = []
            for await output in group { if let output { outputs.append(output) } }
            return outputs
        }
    }

    static func existingRoots(_ locations: Locations) -> [URL] {
        var seen: Set<FileID> = []
        return projectRoots.compactMap { relative in
            let url = locations.inHome(relative)
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
                  seen.insert(FileID(device: info.st_dev, inode: info.st_ino)).inserted else { return nil }
            return url
        }
    }

    /// A worktree's `.git` is a file reading "gitdir: <repo>/.git/worktrees/<name>".
    static func adminDir(forWorktreeGitFile url: URL) -> URL? {
        guard let text = try? String(contentsOf: url, encoding: .utf8), text.hasPrefix("gitdir: ") else { return nil }
        let path = text.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.contains("/.git/worktrees/") else { return nil }
        return URL(fileURLWithPath: path, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
    }

    /// When the project was last worked on: the newest of its git index and its files near the top, skipping
    /// build folders and hidden files. Editing a source file doesn't change the folder's own date, so files count.
    static func lastActivity(of project: URL) -> Date {
        var newest = [project.appending(path: ".git/index"), DeveloperScanner.adminDir(forWorktreeGitFile: project.appending(path: ".git"))?.appending(path: "index")]
            .compactMap { $0.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate } }
            .max() ?? .distantPast
        var visited = 0
        FileWalker.walk(project) { event in
            visited += 1
            guard visited < 4000 else { return .skipDescendants }
            switch event {
            case .enterDirectory(let entry):
                let skip = entry.depth > 0 && (entry.name.hasPrefix(".") || entry.depth > 3 || artifactRules.contains { $0.folderNames.contains(entry.name) })
                return skip ? .skipDescendants : .proceed
            case .file(let entry):
                if !entry.name.hasPrefix(".") { newest = max(newest, entry.modified) }
                return .proceed
            case .exitDirectory:
                return .proceed
            }
        }
        return newest
    }

    static func worktreeItem(adminDir: URL, locations: Locations, idleCutoff: Date, reporter: ScanReporter) -> CleanupItem? {
        guard let record = WorktreeRecord.load(adminDir: adminDir) else { return nil }
        let label = "\(record.repo.lastPathComponent)/\(record.checkout.lastPathComponent)"
        let blockers = WorktreeSafety.blockers(record)
        let notes = blockers.map(\.description)

        guard !record.isMissing else {
            return CleanupItem(url: adminDir, name: label, size: 0, note: (["Its folder is gone. Tidy clears git's record of it"] + notes).joined(separator: ", "), isRecommended: false)
        }
        reporter.visited(record.checkout.path)
        let active = lastActivity(of: record.checkout)
        let branch = record.branch
        let upstreamGone = branch.map { branch in
            (try? Command.git(["-C", record.repo.path, "for-each-ref", "--format=%(upstream:track)", "refs/heads/\(branch)"]))?.contains("[gone]") ?? false
        } ?? false
        let size = FileWalker.allocatedSize(of: record.checkout)
        reporter.found(size)
        return CleanupItem(
            url: record.checkout, name: label, size: size, date: active,
            note: ([branch.map { "On \($0)" } ?? "Detached HEAD"] + (upstreamGone ? ["its branch was deleted on the remote"] : []) + notes).joined(separator: ", "),
            isRecommended: blockers.isEmpty && (upstreamGone || active < idleCutoff)
        )
    }

    /// A build folder counts only when its project file is a real file beside it, it isn't a checkout itself,
    /// and git tracks nothing inside it.
    static func isRebuildable(_ candidate: ArtifactCandidate, marker: String) -> Bool {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: candidate.project.appending(path: marker).path, isDirectory: &isDirectory), !isDirectory.boolValue,
              !fm.fileExists(atPath: candidate.folder.appending(path: ".git").path) else { return false }
        do {
            return try Command.git(["--no-optional-locks", "-C", candidate.project.path, "ls-files", "--", candidate.folder.lastPathComponent]).isEmpty
        } catch let failure as Command.Failure {
            // Outside a repo nothing is tracked. Any other git error, such as a corrupt index, leaves the answer unknown.
            return failure.message.contains("not a git repository")
        } catch {
            return false
        }
    }

    static func unavailableSimulatorIDs() -> Set<String> {
        guard let json = try? Command.run("/usr/bin/xcrun", ["simctl", "list", "devices", "--json"]),
              let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let runtimes = root["devices"] as? [String: [[String: Any]]] else { return [] }
        return Set(runtimes.values.flatMap { $0 }.filter { $0["isAvailable"] as? Bool == false }.compactMap { $0["udid"] as? String })
    }

    static func unavailableSimulators(reporter: ScanReporter) -> CleanupGroup? {
        guard let json = try? Command.run("/usr/bin/xcrun", ["simctl", "list", "devices", "--json"]),
              let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let runtimes = root["devices"] as? [String: [[String: Any]]] else { return nil }
        let items = runtimes.values.flatMap { $0 }.compactMap { device -> CleanupItem? in
            guard device["isAvailable"] as? Bool == false, let dataPath = device["dataPath"] as? String, let name = device["name"] as? String else { return nil }
            let folder = URL(fileURLWithPath: dataPath).deletingLastPathComponent()
            let size = FileWalker.allocatedSize(of: folder)
            reporter.found(size)
            return CleanupItem(url: folder, name: name, size: size, note: device["availabilityError"] as? String, isRecommended: false)
        }
        guard !items.isEmpty else { return nil }
        return CleanupGroup(id: "simulators", title: "Unavailable simulators", summary: "Simulators whose iOS version isn't installed. Their app data goes with them, so none are ticked.", symbol: "iphone", disposal: .deleteSimulator, items: items)
    }
}
