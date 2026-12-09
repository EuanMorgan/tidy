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
    }

    struct ArtifactGroup {
        let id: String
        let title: String
        let summary: String
        let symbol: String
    }

    static let artifactRules = [
        ArtifactRule(groupID: "node", folderNames: ["node_modules"], markers: ["package.json"]),
        ArtifactRule(groupID: "jsbuild", folderNames: [".next", ".nuxt", ".svelte-kit", ".turbo", ".parcel-cache", ".angular", ".expo"], markers: ["package.json"]),
        ArtifactRule(groupID: "rust", folderNames: ["target"], markers: ["Cargo.toml"]),
        ArtifactRule(groupID: "swift", folderNames: [".build"], markers: ["Package.swift"]),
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
        let artifacts = await concurrentCompactMap(candidates) { candidate -> (String, CleanupItem)? in
            reporter.visited(candidate.folder.path)
            let size = FileWalker.allocatedSize(of: candidate.folder)
            guard size > 0 else { return nil }
            reporter.found(size)
            let active = lastActivity(of: candidate.project)
            return (candidate.groupID, CleanupItem(
                url: candidate.folder, name: "\(candidate.project.lastPathComponent)/\(candidate.folder.lastPathComponent)", size: size, date: active,
                note: candidate.project.path.replacingOccurrences(of: locations.home.path, with: "~"),
                isRecommended: active < idleCutoff
            ))
        }

        var groups: [CleanupGroup] = []
        if !worktrees.isEmpty {
            groups.append(CleanupGroup(
                id: "worktrees", title: "Git worktrees",
                summary: "Extra checkouts of your repos. Git removes a worktree only when it has no uncommitted changes.",
                symbol: "arrow.triangle.branch", disposal: .removeGitWorktree, items: worktrees
            ))
        }
        let artifactsByGroup = Dictionary(grouping: artifacts, by: \.0)
        for group in artifactGroups {
            guard let items = artifactsByGroup[group.id]?.map(\.1) else { continue }
            groups.append(CleanupGroup(id: group.id, title: group.title, summary: group.summary, symbol: group.symbol, disposal: .delete, items: items))
        }
        if locations.isRealHome, let simulators = unavailableSimulators(reporter: reporter) {
            groups.append(simulators)
        }
        return groups + JunkScanner.scan(locations, categories: JunkScanner.developerCategories, reporter: reporter)
    }

    struct ArtifactCandidate: Sendable {
        let groupID: String
        let folder: URL
        let project: URL
    }

    /// Walks the project folders once, noting worktree records and build folders without measuring them yet.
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
                   rule.markers.contains(where: { FileManager.default.fileExists(atPath: project.appending(path: $0).path) }) {
                    artifacts.append(ArtifactCandidate(groupID: rule.groupID, folder: entry.url, project: project))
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

    /// When the project was last worked on: the newest of the folder itself and its git index.
    static func lastActivity(of project: URL) -> Date {
        var candidates = [project.appending(path: ".git/index")]
        if let admin = adminDir(forWorktreeGitFile: project.appending(path: ".git")) {
            candidates.append(admin.appending(path: "index"))
        }
        candidates.append(project)
        return candidates.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max() ?? .distantPast
    }

    static func worktreeItem(adminDir: URL, locations: Locations, idleCutoff: Date, reporter: ScanReporter) -> CleanupItem? {
        let fm = FileManager.default
        guard let gitdirText = try? String(contentsOf: adminDir.appending(path: "gitdir"), encoding: .utf8) else { return nil }
        let worktree = URL(fileURLWithPath: gitdirText.trimmingCharacters(in: .whitespacesAndNewlines)).deletingLastPathComponent().standardizedFileURL
        let repo = adminDir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let label = "\(repo.lastPathComponent)/\(worktree.lastPathComponent)"

        guard fm.fileExists(atPath: worktree.path) else {
            return CleanupItem(url: adminDir, name: label, size: 0, note: "Its folder is already gone. Tidy clears git's record of it.", isRecommended: true)
        }
        reporter.visited(worktree.path)
        // Read activity before asking git anything, since git can rewrite the index.
        let active = lastActivity(of: worktree)
        let head = (try? String(contentsOf: adminDir.appending(path: "HEAD"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let branch = head.hasPrefix("ref: refs/heads/") ? String(head.dropFirst("ref: refs/heads/".count)) : nil
        let isLocked = fm.fileExists(atPath: adminDir.appending(path: "locked").path)
        let status = try? Command.git(["--no-optional-locks", "-C", worktree.path, "status", "--porcelain"])
        let isDirty = status.map { !$0.isEmpty } ?? true
        let upstreamGone = branch.map { branch in
            (try? Command.git(["-C", repo.path, "for-each-ref", "--format=%(upstream:track)", "refs/heads/\(branch)"]))?.contains("[gone]") ?? false
        } ?? false

        var notes = [branch.map { "On \($0)" } ?? "Detached HEAD"]
        if upstreamGone { notes.append("its branch was deleted on the remote") }
        if isDirty { notes.append("has uncommitted changes, so git will keep it") }
        if isLocked { notes.append("locked in git") }

        let size = FileWalker.allocatedSize(of: worktree)
        reporter.found(size)
        return CleanupItem(
            url: worktree, name: label, size: size, date: active, note: notes.joined(separator: ", "),
            isRecommended: !isDirty && !isLocked && (upstreamGone || active < idleCutoff)
        )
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
            return CleanupItem(url: folder, name: name, size: size, note: device["availabilityError"] as? String, isRecommended: true)
        }
        guard !items.isEmpty else { return nil }
        return CleanupGroup(id: "simulators", title: "Unavailable simulators", summary: "Simulators for iOS versions no longer installed. They can't run.", symbol: "iphone", disposal: .deleteSimulator, items: items)
    }
}
