import Foundation
import Synchronization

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
        var survey = survey(locations, reporter: reporter, measuresWorktrees: true)
        let records = survey.worktreeAdminDirs.sorted().compactMap { WorktreeRecord.load(adminDir: URL(fileURLWithPath: $0)) }
        // A worktree in a hidden folder or outside the project roots wasn't measured by the walk. These go one at a
        // time, because each measurement already reads on several threads.
        for record in records where !record.isMissing {
            guard let id = FileID(path: record.checkout.path), survey.sizes[id] == nil else { continue }
            survey.sizes[id] = FileWalker.allocatedSize(of: record.checkout)
        }
        let measured = survey

        // Asking git about each worktree is most of what is left, so it runs on every core.
        let worktrees = await concurrentCompactMap(records) {
            worktreeItem($0, size: measured.size(of: $0.checkout), idleCutoff: idleCutoff, reporter: reporter)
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
        groups += await buildFolderGroups(measured, locations: locations, idleCutoff: idleCutoff, reporter: reporter)
        guard !Task.isCancelled else { return [] }
        if locations.isRealHome, let simulators = unavailableSimulators(reporter: reporter) {
            groups.append(simulators)
        }
        return groups + JunkScanner.scan(locations, categories: JunkScanner.developerCategories, reporter: reporter)
    }

    /// Dependency and build folders only, for the scheduled clean, which never touches worktrees or simulators.
    public static func scanBuildFolders(_ locations: Locations, reporter: ScanReporter, now: Date = .now) async -> [CleanupGroup] {
        let survey = survey(locations, reporter: reporter, measuresWorktrees: false)
        return await buildFolderGroups(survey, locations: locations, idleCutoff: now.addingTimeInterval(-idleDays * 86_400), reporter: reporter)
    }

    static func buildFolderGroups(_ survey: Survey, locations: Locations, idleCutoff: Date, reporter: ScanReporter) async -> [CleanupGroup] {
        let artifacts = await concurrentCompactMap(survey.artifacts) { candidate -> (String, CleanupItem)? in
            guard isRebuildable(candidate, marker: candidate.marker) else { return nil }
            reporter.visited(candidate.folder.path)
            let size = survey.size(of: candidate.folder)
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

    /// What one walk of the project roots finds.
    struct Survey: Sendable {
        var worktreeAdminDirs: Set<String> = []
        var artifacts: [ArtifactCandidate] = []
        /// The size of every build folder found, and of every worktree the walk passed through when it was asked to
        /// measure them. Keyed by file identity, because git and the walk can spell one folder's path differently.
        /// Package managers clone one copy of a package into many projects, so a cloned file's space is split
        /// evenly between its copies. One with a copy outside the walk, such as in pnpm's store, counts for
        /// nothing, because removing the folder leaves that copy holding the space.
        var sizes: [FileID: Int64] = [:]

        func size(of folder: URL) -> Int64 {
            FileID(path: folder.path).flatMap { sizes[$0] } ?? FileWalker.allocatedSize(of: folder)
        }
    }

    /// Finds the worktrees and build folders and measures them in the same walk, so no file is read twice.
    static func survey(_ locations: Locations, reporter: ScanReporter, measuresWorktrees: Bool) -> Survey {
        struct Folder {
            /// False inside `.git`, a build folder or a hidden folder, where nothing is looked for.
            var isSearched = true
            /// True in a build folder or worktree and everything below it, where every file counts towards its size.
            var isMeasured = false
            /// True for the build folder or worktree itself, whose size is kept.
            var isKept = false
            var files = 0
            /// The build folders and worktrees this folder is in, the folder itself last when it is one.
            var keptFolders: [KeptFolder] = []
            var clones: [CloneLedger.Clone] = []
        }
        final class KeptFolder: Sendable {
            let clones = Mutex([CloneLedger.Clone]())
        }
        let found = Mutex(Survey())
        let kept = Mutex([FileID: (size: Int64, folder: KeptFolder)]())
        let ledger = CloneLedger()
        let enter: (ParallelWalk<Folder>.Node, String) -> Folder? = { parent, name in
            let around = parent.folder.keptFolders
            guard parent.folder.isSearched else { return Folder(isSearched: false, isMeasured: true, keptFolders: around) }
            // A folder the search stays out of is still read when it counts towards a worktree's size.
            let unsearched = parent.folder.isMeasured ? Folder(isSearched: false, isMeasured: true, keptFolders: around) : nil
            let path = parent.path + "/" + name
            if name == ".git" {
                let records = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path).appending(path: "worktrees"), includingPropertiesForKeys: nil)) ?? []
                found.withLock { $0.worktreeAdminDirs.formUnion(records.map { $0.resolvingSymlinksInPath().path }) }
                return unsearched
            }
            if let rule = artifactRules.first(where: { $0.folderNames.contains(name) }) {
                let folder = URL(fileURLWithPath: path)
                let project = folder.deletingLastPathComponent()
                if let marker = rule.markers.first(where: { FileManager.default.fileExists(atPath: project.appending(path: $0).path) }) {
                    found.withLock { $0.artifacts.append(ArtifactCandidate(groupID: rule.groupID, folder: folder, project: project, marker: marker, pins: rule.pins)) }
                    return Folder(isSearched: false, isMeasured: true, isKept: true, keptFolders: around + [KeptFolder()])
                }
            }
            // Hidden folders and dependency folders without a project file beside them hold nothing Tidy cleans.
            if name.hasPrefix(".") || name == "node_modules" { return unsearched }
            return Folder(isMeasured: parent.folder.isMeasured, keptFolders: around)
        }
        for root in existingRoots(locations) {
            let walk = ParallelWalk(enter: enter)
            walk.file = { node, file in
                if let clone = file.clone { node.folder.clones.append(clone) }
                guard node.folder.isSearched else { return }
                node.folder.files += 1
                guard strcmp(file.name, ".git") == 0, let admin = adminDir(forWorktreeGitFile: URL(fileURLWithPath: node.path + "/.git")) else { return }
                found.withLock { _ = $0.worktreeAdminDirs.insert(admin.resolvingSymlinksInPath().path) }
                if measuresWorktrees {
                    node.folder.isMeasured = true
                    node.folder.isKept = true
                    node.folder.keptFolders.append(KeptFolder())
                }
            }
            walk.leave = { node in
                if node.folder.isSearched { reporter.visited(node.folder.files, in: node.path) }
                let clones = node.folder.clones
                if !clones.isEmpty {
                    ledger.record(clones)
                    for folder in node.folder.keptFolders { folder.clones.withLock { $0 += clones } }
                }
                guard node.folder.isKept, let id = FileID(path: node.path), let folder = node.folder.keptFolders.last else { return }
                kept.withLock { $0[id] = (node.size, folder) }
            }
            _ = walk.run(root.path, Folder())
        }
        // A clone's copies can sit under different roots, so sizes are settled once every root is read.
        var survey = found.withLock { $0 }
        for (id, measured) in kept.withLock({ $0 }) {
            survey.sizes[id] = measured.size - ledger.overcount(measured.folder.clones.withLock { $0 }, whenRemoved: true)
        }
        return survey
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

    static func worktreeItem(_ record: WorktreeRecord, size: Int64, idleCutoff: Date, reporter: ScanReporter) -> CleanupItem {
        let label = "\(record.repo.lastPathComponent)/\(record.checkout.lastPathComponent)"
        let blockers = WorktreeSafety.blockers(record)
        let notes = blockers.map(\.description)

        guard !record.isMissing else {
            return CleanupItem(url: record.adminDir, name: label, size: 0, note: (["Its folder is gone. Tidy clears git's record of it"] + notes).joined(separator: ", "), isRecommended: false)
        }
        reporter.visited(record.checkout.path)
        let active = lastActivity(of: record.checkout)
        let branch = record.branch
        let upstreamGone = branch.map { branch in
            (try? Command.git(["-C", record.repo.path, "for-each-ref", "--format=%(upstream:track)", "refs/heads/\(branch)"]))?.contains("[gone]") ?? false
        } ?? false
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
