import Foundation
import Testing
@testable import TidyCore

final class FixtureHome {
    let root: URL
    var locations: Locations { Locations(home: root, applicationFolders: [root.appending(path: "Applications")]) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "tidy-tests-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func file(_ path: String, bytes: Int = 4096, fill: UInt8 = 1) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: fill, count: bytes).write(to: url)
        return url
    }

    /// A copy-on-write clone, which holds the same blocks on disk as the file it was made from.
    func clone(_ from: String, to path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard clonefile(root.appending(path: from).path, url.path, 0) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}

@Suite struct SafetyPolicyTests {
    let policy = SafetyPolicy(locations: Locations(home: URL(fileURLWithPath: "/Users/sam"), applicationFolders: [URL(fileURLWithPath: "/Applications")]))

    @Test func refusesTheFoldersAPersonKeepsFilesIn() {
        for path in ["/Users/sam", "/Users/sam/Library", "/Users/sam/Documents", "/Users/sam/Library/Caches", "/Users/sam/Library/Caches/", "/Users/sam/.Trash"] {
            #expect(policy.refusal(for: URL(fileURLWithPath: path)) != nil, "\(path) should be refused")
        }
    }

    @Test func refusesPathsOutsideHome() {
        #expect(policy.refusal(for: URL(fileURLWithPath: "/etc/hosts")) != nil)
        #expect(policy.refusal(for: URL(fileURLWithPath: "/Users/samantha/file.zip")) != nil)
        #expect(policy.refusal(for: URL(fileURLWithPath: "/Users/sam/Library/Caches/../../../other/x")) != nil)
    }

    @Test func allowsItemsInsideHomeAndAppBundles() {
        for path in ["/Users/sam/Library/Caches/com.acme.app", "/Users/sam/Movies/holiday.mov", "/Users/sam/.Trash/old.zip", "/Applications/Acme.app", "/Applications/Acme Suite/Acme.app"] {
            #expect(policy.refusal(for: URL(fileURLWithPath: path)) == nil, "\(path) should be allowed")
        }
    }

    @Test func refusesNonAppsInApplications() {
        #expect(policy.refusal(for: URL(fileURLWithPath: "/Applications/readme.txt")) != nil)
        #expect(policy.refusal(for: URL(fileURLWithPath: "/Applications/Utilities")) != nil)
    }
}

@Suite struct ScannerTests {
    @Test func junkScanListsCachesLogsAndBrokenDownloadsButSkipsProtectedCaches() throws {
        let home = try FixtureHome()
        try home.file("Library/Caches/com.acme.app/data.bin")
        try home.file("Library/Caches/CloudKit/state.db")
        try home.file("Library/Logs/acme.log")
        let stale = try home.file("Downloads/movie.mov.crdownload")
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-3 * 86_400)], ofItemAtPath: stale.path)
        try home.file("Downloads/still-going.zip.crdownload")
        try home.file("Downloads/archive.part/notes.txt")
        try home.file("Downloads/keep.pdf")
        try home.file("Library/Caches/JetBrains/IntelliJIdea/LocalHistory/changes.storageData")

        let groups = JunkScanner.scan(home.locations, reporter: ScanReporter())

        #expect(groups.map(\.id) == ["caches", "logs", "downloads"])
        #expect(groups.map { $0.items.map(\.name) } == [["com.acme.app"], ["acme.log"], ["movie.mov.crdownload"]])
        #expect(groups.map(\.disposal) == [.delete, .delete, .moveToTrash])
    }

    @Test func duplicateFinderKeepsTheOldestCopyAndIgnoresHardLinks() throws {
        let home = try FixtureHome()
        let original = try home.file("Documents/report.bin", bytes: 2_000_000, fill: 7)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: original.path)
        try home.file("Desktop/report copy.bin", bytes: 2_000_000, fill: 7)
        try home.file("Downloads/report.bin", bytes: 2_000_000, fill: 7)
        let link = home.root.appending(path: "Documents/report-link.bin")
        try FileManager.default.linkItem(at: original, to: link)
        var sameStartDifferentEnd = Data(repeating: 7, count: 2_000_000)
        sameStartDifferentEnd[1_999_999] = 8
        try sameStartDifferentEnd.write(to: home.root.appending(path: "Documents/report-v2.bin"))

        let sets = DuplicateFinder.scan(home.locations, minimumSize: 1 << 20, reporter: ScanReporter())

        #expect(sets.count == 1)
        let copies = try #require(sets.first).items
        #expect(copies.count == 3)
        let kept = copies.filter { !$0.isRecommended }.map(\.url.path)
        #expect(kept == [original.path] || kept == [link.path])
    }

    @Test func largeFileScanGroupsByKindAndSkipsLibraryHiddenFoldersAndRepos() throws {
        let home = try FixtureHome()
        try home.file("Movies/trip.mov", bytes: 3_000_000)
        try home.file("Downloads/tool.dmg", bytes: 3_000_000)
        try home.file("Downloads/notes.txt", bytes: 1000)
        try home.file("Library/big.cache", bytes: 3_000_000)
        try home.file(".hidden/big.bin", bytes: 3_000_000)
        try home.file("Dev/game/.git/HEAD", bytes: 10)
        try home.file("Dev/game/assets/trailer.mp4", bytes: 3_000_000)

        let groups = LargeFileScanner.scan(home.locations, minimumSize: 2_000_000, reporter: ScanReporter())

        #expect(groups.map(\.id) == ["video", "installers"])
        #expect(groups.flatMap(\.items).map(\.name) == ["trip.mov", "tool.dmg"])
    }

    @Test func leftoversMatchBundleIDAndExactAppName() throws {
        let home = try FixtureHome()
        try home.file("Library/Preferences/com.acme.Widget.plist")
        try home.file("Library/Application Support/Widget/state.json")
        try home.file("Library/Caches/com.acme.Widget.helper/cache.db")
        try home.file("Library/Caches/com.acme.WidgetPro/cache.db")
        try home.file("Library/Preferences/com.acme.Widget.Pro.plist")
        try home.file("Library/Preferences/ByHost/com.acme.Widget.0F1E2D3C-AAAA-BBBB-CCCC-112233445566.plist")
        try home.file("Library/Application Support/Widgets/other.json")
        let app = InstalledApp(url: home.root.appending(path: "Applications/Widget.app"), name: "Widget", bundleID: "com.acme.Widget", version: nil, size: 0, lastUsed: nil)

        let leftovers = AppCatalog.leftovers(for: app, home.locations).sorted { $0.name < $1.name }

        #expect(leftovers.map(\.name) == [
            "Application Support/Widget",
            "Preferences/ByHost/com.acme.Widget.0F1E2D3C-AAAA-BBBB-CCCC-112233445566.plist",
            "Preferences/com.acme.Widget.plist",
        ])
        #expect(leftovers.map(\.isRecommended) == [false, true, true])
    }

    @Test func spaceLensCountsEveryByteButOnlyKeepsLargeNodes() async throws {
        let home = try FixtureHome()
        try home.file("Movies/big.mov", bytes: 2 * 1_048_576)
        for index in 0..<10 { try home.file("Notes/note\(index).txt", bytes: 4096) }

        let map = await SpaceLens.map(home.root, reporter: ScanReporter())

        let movies = try #require(map.children.first)
        #expect(map.children.map(\.name) == ["Movies"])
        #expect(movies.children.map(\.name) == ["big.mov"])
        #expect(map.size >= 2 * 1_048_576 + 10 * 4096)
        #expect(map.otherSize >= 10 * 4096)
    }
}

@Suite struct SpaceLensTests {
    @Test func aFileAndItsCloneTakeTheSpaceOfOneFile() async throws {
        let home = try FixtureHome()
        try home.file("first/video.mov", bytes: 2 * 1_048_576)
        try home.clone("first/video.mov", to: "second/video.mov")

        let map = await SpaceLens.map(home.root, reporter: ScanReporter())

        #expect(map.size == 2 * 1_048_576)
        #expect(map.children.map(\.name) == ["first", "second"])
        #expect(map.children.map(\.size) == [1_048_576, 1_048_576])
    }

    @Test func anUnreadableFolderDoesNotBreakTheMap() async throws {
        let home = try FixtureHome()
        try home.file("Movies/big.mov", bytes: 2 * 1_048_576)
        try home.file("Locked/secret.bin", bytes: 2 * 1_048_576)
        let locked = home.root.appending(path: "Locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let map = await SpaceLens.map(home.root, reporter: ScanReporter())

        #expect(map.url.path == home.root.path)
        #expect(map.children.map(\.name) == ["Movies"])
    }

    @Test func aLargeFileDeepInTheTreeShowsUnderEveryFolderAboveItAndEachFolderKeepsItsLargest() async throws {
        let megabyte = 1_048_576
        let home = try FixtureHome()
        try home.file("Movies/2024/trip/day1.mov", bytes: 3 * megabyte)
        try home.file("Movies/2024/trip/day2.mov", bytes: 2 * megabyte)
        try home.file("Movies/2024/trip/day3.mov", bytes: megabyte)
        try home.file("Movies/2024/notes.txt", bytes: 4096)

        let map = await SpaceLens.map(home.root, reporter: ScanReporter(), maximumChildren: 2)

        let trip = try #require(map.children.first?.children.first?.children.first)
        #expect(map.size == 6 * megabyte + 4096)
        #expect(map.children.map(\.name) == ["Movies"])
        #expect(map.children[0].children.map(\.name) == ["2024"])
        #expect(map.children[0].children[0].size == 6 * megabyte + 4096)
        #expect(trip.url.resolvingSymlinksInPath().path == home.root.appending(path: "Movies/2024/trip").path)
        #expect(trip.size == 6 * megabyte)
        #expect(trip.children.map(\.name) == ["day1.mov", "day2.mov"])
        #expect(trip.otherSize == megabyte)
    }
}

@Suite struct FileWalkerTests {
    @Test func sizingCountsEveryNameAndStaysOutOfLinksAndFoldersItCannotRead() throws {
        let home = try FixtureHome()
        let first = try home.file("tree/a/first.bin", bytes: 8192)
        try home.file("tree/a/b/c/deep.bin", bytes: 4096)
        try home.file("tree/a/locked/secret.bin", bytes: 4096)
        try home.file("tree/a/locked/below/more.bin", bytes: 4096)
        try home.file("tree/z/last.bin", bytes: 4096)
        try home.file("outside/huge.bin", bytes: 1_048_576)
        try FileManager.default.createSymbolicLink(at: home.root.appending(path: "tree/a/b/shortcut"), withDestinationURL: home.root.appending(path: "outside"))
        try FileManager.default.linkItem(at: first, to: home.root.appending(path: "tree/a/b/c/first-again.bin"))
        let locked = home.root.appending(path: "tree/a/locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        // first.bin under both of its names, deep.bin and last.bin. Nothing from the locked folder or through the link.
        #expect(FileWalker.allocatedSize(of: home.root.appending(path: "tree")) == 8192 + 8192 + 4096 + 4096)
        #expect(FileWalker.allocatedSize(of: first) == 8192)
        #expect(FileWalker.allocatedSize(of: home.root.appending(path: "tree/a/b/shortcut")) == 0)
        #expect(FileWalker.allocatedSize(of: home.root.appending(path: "missing")) == 0)
    }

    @Test func theNewestChangeCanBeDeepInsideAFolder() throws {
        let home = try FixtureHome()
        let deep = try home.file("tree/a/b/deep.bin")
        try home.file("tree/top.bin")
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        for path in ["tree", "tree/a", "tree/a/b", "tree/top.bin"] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: home.root.appending(path: path).path)
        }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: deep.path)

        #expect(FileWalker.usage(of: home.root.appending(path: "tree")).newest == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(FileWalker.usage(of: home.root.appending(path: "tree/top.bin")).newest == old)
        #expect(FileWalker.usage(of: home.root.appending(path: "missing")).newest == nil)
    }
}

@Suite struct NestedItemTests {
    @Test func countsAFolderInsideAnotherListedFolderOnce() {
        let worktree = CleanupItem(url: URL(fileURLWithPath: "/Users/sam/.t3/worktrees/app/feature"), size: 100, isRecommended: true)
        let nested = CleanupItem(url: URL(fileURLWithPath: "/Users/sam/.t3/worktrees/app/feature/node_modules"), size: 60, isRecommended: true)
        let sibling = CleanupItem(url: URL(fileURLWithPath: "/Users/sam/.t3/worktrees/app/feature-two/node_modules"), size: 40, isRecommended: true)

        #expect([nested, worktree, sibling].outermost().map(\.size) == [100, 40])
    }
}

@Suite struct DuplicateSetTests {
    let keeper = CleanupItem(url: URL(fileURLWithPath: "/Users/sam/Documents/a.bin"), size: 10, isRecommended: false)
    let copy = CleanupItem(url: URL(fileURLWithPath: "/Users/sam/Desktop/a.bin"), size: 10, isRecommended: true)

    @Test func tickingTheWholeSetLeavesTheKeptCopy() {
        let set = CleanupGroup(id: "a", title: "a.bin", summary: "", symbol: "", disposal: .moveToTrash, items: [keeper, copy], keepsOne: true)
        #expect(set.groupSelection.map(\.url) == [copy.url])
    }

    @Test func aSetWithEveryCopyTickedRemovesNothing() {
        let set = CleanupGroup(id: "a", title: "a.bin", summary: "", symbol: "", disposal: .moveToTrash, items: [keeper, copy], keepsOne: true)
        #expect(set.itemsToRemove([keeper.url, copy.url]).isEmpty)
    }

    @Test func aSetWhoseKeptCopyIsGoneRemovesNothing() throws {
        let home = try FixtureHome()
        let onDisk = try home.file("Desktop/a.bin")
        let missing = CleanupItem(url: home.root.appending(path: "Documents/a.bin"), size: 10, isRecommended: false)
        let present = CleanupItem(url: onDisk, size: 10, isRecommended: true)
        let set = CleanupGroup(id: "a", title: "a.bin", summary: "", symbol: "", disposal: .moveToTrash, items: [missing, present], keepsOne: true)
        #expect(set.itemsToRemove([present.url]).isEmpty)
    }
}

@Suite struct DisposerTests {
    @Test func refusesAnythingReachedThroughALinkInsideHome() throws {
        let home = try FixtureHome()
        let precious = try home.file("Documents/thesis/draft.txt")
        try FileManager.default.createSymbolicLink(at: home.root.appending(path: ".npm"), withDestinationURL: home.root.appending(path: "Documents"))
        let throughLink = home.root.appending(path: ".npm/thesis")

        let report = Disposer(locations: home.locations).dispose([CleanupItem(url: throughLink, size: 4096, isRecommended: true)], as: .delete)

        #expect(report.failures.count == 1)
        #expect(FileManager.default.fileExists(atPath: precious.path))
    }

    @Test func anItemAlreadyGoneFreesNothingAndIsNotAFailure() throws {
        let home = try FixtureHome()
        let gone = home.root.appending(path: "Library/Caches/com.gone.app")

        let report = Disposer(locations: home.locations).dispose([CleanupItem(url: gone, size: 4096, isRecommended: true)], as: .delete)

        #expect(report.freedBytes == 0)
        #expect(report.failures.isEmpty)
    }

    @Test func refusesAPathReachedThroughALinkOutOfHome() throws {
        let home = try FixtureHome()
        let outside = try FixtureHome()
        try outside.file(".npm/_cacache/index")
        try FileManager.default.createSymbolicLink(at: home.root.appending(path: ".npm"), withDestinationURL: outside.root.appending(path: ".npm"))
        let target = home.root.appending(path: ".npm/_cacache")

        let report = Disposer(locations: home.locations).dispose([CleanupItem(url: target, size: 1, isRecommended: true)], as: .delete)

        #expect(report.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: outside.root.appending(path: ".npm/_cacache/index").path))
    }

    @Test func deletesAllowedItemsAndReportsRefusedOnes() throws {
        let home = try FixtureHome()
        let cache = try home.file("Library/Caches/com.acme.app/data.bin", bytes: 8192)
        let cacheFolder = cache.deletingLastPathComponent()
        let library = home.root.appending(path: "Library")
        let items = [
            CleanupItem(url: cacheFolder, size: 8192, isRecommended: true),
            CleanupItem(url: library, size: 1, isRecommended: true),
        ]

        let report = Disposer(locations: home.locations).dispose(items, as: .delete)

        #expect(!FileManager.default.fileExists(atPath: cacheFolder.path))
        #expect(FileManager.default.fileExists(atPath: library.path))
        #expect(report.removed == [cacheFolder])
        #expect(report.failures.map(\.url) == [library])
        #expect(report.freedBytes == 8192)
    }
}

@Suite struct CloneSizeTests {
    @Test func clonedPackagesAreSplitBetweenProjectsAndCountForNothingWhenACopyElsewhereKeepsTheSpace() async throws {
        let home = try FixtureHome()
        for project in ["one", "two", "three"] { try home.file("Dev/\(project)/package.json", bytes: 10) }
        try home.file("Dev/one/node_modules/pkg/index.js", bytes: 1_048_576)
        try home.clone("Dev/one/node_modules/pkg/index.js", to: "Dev/two/node_modules/pkg/index.js")
        try home.file("Documents/vendor/blob", bytes: 1_048_576)
        try home.clone("Documents/vendor/blob", to: "Dev/three/node_modules/pkg/index.js")
        try home.file("Dev/three/node_modules/pkg/built.js", bytes: 4096)

        let groups = await DeveloperScanner.scan(home.locations, reporter: ScanReporter())
        let sizes = Dictionary(uniqueKeysWithValues: groups.flatMap(\.items).map { ($0.name, $0.size) })

        // One megabyte shared by two projects is half each. The copy in Documents outlives three's, leaving only built.js.
        let expected: [String: Int64] = ["one/node_modules": 524_288, "two/node_modules": 524_288, "three/node_modules": 4096]
        #expect(sizes == expected)
    }
}

@Suite struct DeletionTests {
    @Test func deletingAFolderRemovesALinkInsideItButNotWhatTheLinkPointsAt() throws {
        let home = try FixtureHome()
        let kept = try home.file("Documents/thesis/draft.txt")
        let cache = try home.file("Library/Caches/com.acme.app/a/b/data.bin").deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(at: cache.appending(path: "a/shortcut"), withDestinationURL: kept.deletingLastPathComponent())

        let report = Disposer(locations: home.locations).dispose([CleanupItem(url: cache, size: 4096, isRecommended: true)], as: .delete)

        #expect(report.removed == [cache])
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func progressCountsEveryItemAndTheBytesOfTheOnesRemoved() throws {
        let home = try FixtureHome()
        let items = [
            CleanupItem(url: try home.file("Library/Caches/one/data.bin").deletingLastPathComponent(), size: 10, isRecommended: true),
            CleanupItem(url: home.root.appending(path: "Library/Caches/already-gone"), size: 500, isRecommended: true),
            CleanupItem(url: try home.file("Library/Caches/two/data.bin").deletingLastPathComponent(), size: 20, isRecommended: true),
        ]
        let reporter = ScanReporter()

        _ = Disposer(locations: home.locations).dispose(items, as: .delete, reporter: reporter)

        #expect(reporter.snapshot.filesVisited == 3)
        #expect(reporter.snapshot.bytesFound == 30)
    }
}

@Suite struct DeveloperScannerTests {
    func git(_ directory: URL, _ arguments: String...) throws {
        try Command.git(["-c", "user.name=Tidy", "-c", "user.email=tidy@example.com", "-C", directory.path] + arguments)
    }

    func backdate(_ url: URL, days: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-days * 86_400)], ofItemAtPath: url.path)
    }

    @Test func findsWorktreesAndBuildFoldersAndTicksOnlyIdleCleanOnes() async throws {
        let home = try FixtureHome()
        let repo = home.root.appending(path: "Dev/app")
        try home.file("Dev/app/package.json", bytes: 10)
        try home.file("Dev/app/node_modules/left-pad/index.js")
        try home.file("Dev/app/target/debug/app")
        try git(repo, "init", "-q", "-b", "main")
        try git(repo, "add", "package.json")
        try git(repo, "commit", "-qm", "init")
        for name in ["old", "dirty", "fresh"] {
            try git(repo, "worktree", "add", "-q", "-b", name, home.root.appending(path: ".t3/worktrees/app/\(name)").path)
        }
        try home.file(".t3/worktrees/app/dirty/scratch.txt")
        for name in ["old", "dirty"] {
            try backdate(repo.appending(path: ".git/worktrees/\(name)/index"), days: 60)
            try backdate(home.root.appending(path: ".t3/worktrees/app/\(name)/package.json"), days: 60)
            try backdate(home.root.appending(path: ".t3/worktrees/app/\(name)"), days: 60)
        }
        try backdate(repo.appending(path: ".git/index"), days: 60)
        try backdate(repo.appending(path: "package.json"), days: 60)
        try backdate(repo, days: 60)

        let groups = await DeveloperScanner.scan(home.locations, reporter: ScanReporter())

        #expect(groups.map(\.id) == ["worktrees", "node"])
        let worktrees = try #require(groups.first).items.sorted { $0.name < $1.name }
        #expect(worktrees.map(\.name) == ["app/dirty", "app/fresh", "app/old"])
        #expect(worktrees.map(\.isRecommended) == [false, false, true])
        #expect(worktrees[0].note?.contains("uncommitted changes") == true)
        #expect(groups[1].items.map(\.name) == ["app/node_modules"])
        #expect(groups[1].items.map(\.isRecommended) == [true])
    }

    @Test func aWorktreeCountsItsHiddenAndBuildFoldersAndABuildFolderCountsEverythingInIt() async throws {
        let home = try FixtureHome()
        let repo = home.root.appending(path: "Dev/app")
        try home.file("Dev/app/package.json", bytes: 10)
        try home.file("Dev/app/node_modules/left-pad/index.js")
        try home.file("Dev/app/node_modules/.bin/left-pad")
        try git(repo, "init", "-q", "-b", "main")
        try git(repo, "add", "package.json")
        try git(repo, "commit", "-qm", "init")
        try git(repo, "worktree", "add", "-q", "-b", "listed", home.root.appending(path: ".t3/worktrees/app/listed").path)
        try git(repo, "worktree", "add", "-q", "-b", "tucked", repo.appending(path: ".claude/worktrees/tucked").path)
        try home.file(".t3/worktrees/app/listed/.cache/blob.bin", bytes: 8192)
        try home.file(".t3/worktrees/app/listed/node_modules/pkg/index.js")
        try home.file("Dev/app/.claude/worktrees/tucked/notes.txt")

        let groups = await DeveloperScanner.scan(home.locations, reporter: ScanReporter())
        let sizes = Dictionary(uniqueKeysWithValues: groups.flatMap(\.items).map { ($0.name, $0.size) })

        // Every file takes 4096 bytes but blob.bin, which takes 8192. A checkout also holds package.json and its .git file.
        let expected: [String: Int64] = [
            "app/listed": 20480,
            "app/tucked": 12288,
            "app/node_modules": 8192,
            "listed/node_modules": 4096,
        ]
        #expect(sizes == expected)
    }

    @Test func removesACleanWorktreeButGitKeepsADirtyOne() throws {
        let home = try FixtureHome()
        let repo = home.root.appending(path: "Dev/app")
        try home.file("Dev/app/README", bytes: 10)
        try git(repo, "init", "-q", "-b", "main")
        try git(repo, "add", "README")
        try git(repo, "commit", "-qm", "init")
        let clean = home.root.appending(path: "Dev/app-clean")
        let dirty = home.root.appending(path: "Dev/app-dirty")
        try git(repo, "worktree", "add", "-q", "-b", "clean", clean.path)
        try git(repo, "worktree", "add", "-q", "-b", "dirty", dirty.path)
        try home.file("Dev/app-dirty/README", bytes: 20, fill: 9)

        let report = Disposer(locations: home.locations).dispose(
            [CleanupItem(url: clean, size: 1, isRecommended: true), CleanupItem(url: dirty, size: 1, isRecommended: true)],
            as: .removeGitWorktree
        )

        #expect(report.removed == [clean])
        #expect(report.failures.map(\.url) == [dirty])
        #expect(!FileManager.default.fileExists(atPath: clean.path))
        #expect(FileManager.default.fileExists(atPath: dirty.appending(path: "README").path))
        let list = try Command.git(["-C", repo.path, "worktree", "list"])
        #expect(!list.contains("app-clean"))
        #expect(list.contains("app-dirty"))
    }
}

@Suite struct WorktreeSafetyTests {
    let fixture: FixtureHome
    let repo: URL

    init() throws {
        fixture = try FixtureHome()
        repo = fixture.root.appending(path: "Dev/app")
        try fixture.file("Dev/app/README", bytes: 10)
        try fixture.file("Dev/app/.gitignore", bytes: 0)
        try "node_modules/\n.env\n".write(to: repo.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        try git("init", "-q", "-b", "main")
        try git("add", "README", ".gitignore")
        try git("commit", "-qm", "init")
    }

    @discardableResult
    func git(_ arguments: String...) throws -> String {
        try Command.git(["-c", "user.name=Tidy", "-c", "user.email=tidy@example.com", "-C", repo.path] + arguments)
    }

    func addWorktree(_ name: String, detached: Bool = false) throws -> URL {
        let checkout = fixture.root.appending(path: "Dev/\(name)")
        if detached { try git("worktree", "add", "-q", "--detach", checkout.path) } else { try git("worktree", "add", "-q", "-b", name, checkout.path) }
        return checkout
    }

    func remove(_ url: URL) -> DisposalReport {
        Disposer(locations: fixture.locations).dispose([CleanupItem(url: url, size: 1, isRecommended: true)], as: .removeGitWorktree)
    }

    @Test func rebuildableIgnoredFilesDoNotBlockRemoval() throws {
        let checkout = try addWorktree("deps")
        try fixture.file("Dev/deps/node_modules/pkg/index.js")

        let report = remove(checkout)

        #expect(report.removed == [checkout])
        #expect(report.freedBytes == 1)
        #expect(!FileManager.default.fileExists(atPath: checkout.path))
    }

    @Test func anIgnoredEnvFileIsNotTickedAndSaysItGoesToTheTrash() async throws {
        _ = try addWorktree("secrets")
        try fixture.file("Dev/secrets/.env", bytes: 20)

        let item = try #require(await DeveloperScanner.scan(fixture.locations, reporter: ScanReporter()).first { $0.id == "worktrees" }?.items.first)

        #expect(!item.isRecommended)
        #expect(item.note?.contains("ignored files such as .env, so it goes to the Trash") == true)
    }

    @Test func aWorktreeWithAnIgnoredEnvFileGoesToTheTrashAndGitForgetsIt() throws {
        let name = "tidy-test-\(UUID().uuidString)"
        let checkout = try addWorktree(name)
        try fixture.file("Dev/\(name)/.env", bytes: 20)
        let inTrash = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash/\(name)")
        defer { try? FileManager.default.removeItem(at: inTrash) }

        let report = remove(checkout)

        #expect(report.removed == [checkout])
        #expect(report.trashedBytes == 1)
        #expect(FileManager.default.fileExists(atPath: inTrash.appending(path: ".env").path))
        #expect(!(try git("worktree", "list")).contains(name))
    }

    @Test func keepsAWorktreeWhoseDetachedCommitIsOnNoBranch() throws {
        let checkout = try addWorktree("experiment", detached: true)
        try fixture.file("Dev/experiment/idea.txt", bytes: 10)
        try Command.git(["-c", "user.name=Tidy", "-c", "user.email=tidy@example.com", "-C", checkout.path, "add", "idea.txt"])
        try Command.git(["-c", "user.name=Tidy", "-c", "user.email=tidy@example.com", "-C", checkout.path, "commit", "-qm", "idea"])

        let report = remove(checkout)

        #expect(report.removed.isEmpty)
        #expect(report.failures.first?.reason.contains("isn't on any branch or tag") == true)
        #expect(FileManager.default.fileExists(atPath: checkout.appending(path: "idea.txt").path))
    }

    @Test func keepsAWorktreeWithAFileMarkedAssumeUnchanged() throws {
        let checkout = try addWorktree("tweaks")
        try Command.git(["-C", checkout.path, "update-index", "--assume-unchanged", "README"])
        try "local edit".write(to: checkout.appending(path: "README"), atomically: true, encoding: .utf8)

        let report = remove(checkout)

        #expect(report.removed.isEmpty)
        #expect(try String(contentsOf: checkout.appending(path: "README"), encoding: .utf8) == "local edit")
    }

    @Test func clearingOneStaleRecordLeavesTheOthers() throws {
        let first = try addWorktree("gone-one")
        let second = try addWorktree("gone-two")
        try FileManager.default.removeItem(at: first)
        try FileManager.default.removeItem(at: second)
        let records = repo.appending(path: ".git/worktrees")

        let report = remove(records.appending(path: "gone-one"))

        #expect(report.removed.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: records.path) == ["gone-two"])
    }
}

@Suite struct BuildFolderTests {
    @Test func skipsFoldersThatHoldTrackedFilesOrHaveAFakeProjectFile() async throws {
        let home = try FixtureHome()
        let project = home.root.appending(path: "Dev/tool")
        try home.file("Dev/tool/Cargo.toml", bytes: 10)
        try home.file("Dev/tool/target/backup/important.db")
        try Command.git(["-C", project.path, "init", "-q"])
        try Command.git(["-C", project.path, "add", "Cargo.toml", "target"])
        try home.file("Dev/odd/Cargo.toml/readme")
        try home.file("Dev/odd/target/debug/odd")

        let groups = await DeveloperScanner.scan(home.locations, reporter: ScanReporter())

        #expect(!groups.contains { $0.id == "rust" })
    }

    @Test func aBuildFolderIsLeftOutWhenGitCannotSayWhatItTracks() async throws {
        let home = try FixtureHome()
        let project = home.root.appending(path: "Dev/web")
        try home.file("Dev/web/package.json", bytes: 10)
        try home.file("Dev/web/node_modules/pkg/index.js")
        try Command.git(["-C", project.path, "init", "-q"])
        try Data("not an index".utf8).write(to: project.appending(path: ".git/index"))

        let groups = await DeveloperScanner.scan(home.locations, reporter: ScanReporter())

        #expect(!groups.contains { $0.id == "node" })
    }

    @Test func aRecentlyEditedSourceFileKeepsBuildFoldersUnticked() async throws {
        let home = try FixtureHome()
        let project = home.root.appending(path: "Dev/web")
        try home.file("Dev/web/package.json", bytes: 10)
        try home.file("Dev/web/node_modules/pkg/index.js")
        try home.file("Dev/web/src/app/main.ts", bytes: 10)
        let old = Date.now.addingTimeInterval(-60 * 86_400)
        for path in ["package.json", "src", "src/app", ""] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: project.appending(path: path).path)
        }

        let item = try #require(await DeveloperScanner.scan(home.locations, reporter: ScanReporter()).first { $0.id == "node" }?.items.first)

        #expect(!item.isRecommended)
    }
}

@Suite struct HousekeepingTests {
    func backdateTree(_ url: URL, days: Double) throws {
        let date = Date.now.addingTimeInterval(-days * 86_400)
        let paths = [url.path] + (FileManager.default.enumerator(atPath: url.path)?.compactMap { $0 as? String }.map { url.appending(path: $0).path } ?? [])
        for path in paths { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path) }
    }

    @Test func theScheduledCleanTakesOnlyDataThatRebuildsItself() async throws {
        let home = try FixtureHome()
        try home.file("Library/Caches/com.acme.app/data.bin")
        try home.file("Library/Caches/com.busy.app/data.bin")
        try home.file("Library/Logs/acme.log")
        try home.file(".gradle/caches/modules/lib.jar")
        try home.file(".Trash/old.zip")
        let download = try home.file("Downloads/movie.mov.crdownload")
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-3 * 86_400)], ofItemAtPath: download.path)
        try home.file("Dev/web/package.json", bytes: 10)
        try home.file("Dev/web/package-lock.json", bytes: 10)
        try home.file("Dev/web/node_modules/pkg/index.js")
        try home.file("Dev/loose/package.json", bytes: 10)
        try home.file("Dev/loose/node_modules/pkg/index.js")
        try home.file("Dev/tool/pyproject.toml", bytes: 10)
        try home.file("Dev/tool/.venv/lib/site.py")
        for path in ["Library/Caches/com.acme.app", "Library/Logs/acme.log", ".gradle", ".Trash", "Dev"] {
            try backdateTree(home.root.appending(path: path), days: 60)
        }

        let groups = await Housekeeping.scan(home.locations, reporter: ScanReporter())
        let names = Set(Housekeeping.automaticSelection(groups).map { $0.resolvingSymlinksInPath().path.replacingOccurrences(of: home.root.path + "/", with: "") })

        #expect(names == ["Library/Caches/com.acme.app", "Library/Logs/acme.log", "Dev/web/node_modules"])
    }

    @Test func aCacheWithAFolderTidyCannotReadIsNeverCleanedOnItsOwn() async throws {
        let home = try FixtureHome()
        try home.file("Library/Caches/com.acme.app/data.bin")
        try home.file("Library/Caches/com.acme.app/locked/today.bin")
        try backdateTree(home.root.appending(path: "Library/Caches/com.acme.app"), days: 60)
        let locked = home.root.appending(path: "Library/Caches/com.acme.app/locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let groups = await Housekeeping.scan(home.locations, reporter: ScanReporter())

        #expect(Housekeeping.automaticSelection(groups).isEmpty)
    }

    @Test func aReadThatBlocksIsLeftBehindAndAQuickOneIsKept() async {
        let blocked = await Housekeeping.unlessItBlocks(for: 0.2) { Thread.sleep(forTimeInterval: 3); return 1 }
        let quick = await Housekeeping.unlessItBlocks(for: 2) { 2 }
        #expect(blocked == nil)
        #expect(quick == 2)
    }

    @Test func cleansDailyOnlyWhenIdleAndPluggedIn() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let plenty: Int64 = 100_000_000_000
        let dayAgo = now.addingTimeInterval(-25 * 3_600)
        #expect(Housekeeping.due(now: now, lastClean: dayAgo, freeBytes: plenty, idleSeconds: 600, onPower: true) == .daily)
        #expect(Housekeeping.due(now: now, lastClean: nil, freeBytes: plenty, idleSeconds: 600, onPower: true) == .daily)
        #expect(Housekeeping.due(now: now, lastClean: dayAgo, freeBytes: plenty, idleSeconds: 600, onPower: false) == nil)
        #expect(Housekeeping.due(now: now, lastClean: dayAgo, freeBytes: plenty, idleSeconds: 60, onPower: true) == nil)
        #expect(Housekeeping.due(now: now, lastClean: now.addingTimeInterval(-23 * 3_600), freeBytes: plenty, idleSeconds: 600, onPower: true) == nil)
    }

    @Test func lowSpaceCleansRightAwayButAtMostHourly() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let low: Int64 = 15_000_000_000
        #expect(Housekeeping.due(now: now, lastClean: now.addingTimeInterval(-2 * 3_600), freeBytes: low, idleSeconds: 0, onPower: false) == .lowSpace)
        #expect(Housekeeping.due(now: now, lastClean: now.addingTimeInterval(-30 * 60), freeBytes: low, idleSeconds: 0, onPower: false) == nil)
    }

    @Test func aSustainedConditionFiresOncePerEpisode() {
        var condition = SustainedCondition(duration: 300)
        let start = Date(timeIntervalSince1970: 0)
        let at = { (seconds: Double) in start.addingTimeInterval(seconds) }
        #expect(condition.update(true, at: at(0)) == false)
        #expect(condition.update(true, at: at(200)) == false)
        #expect(condition.update(true, at: at(300)) == true)
        #expect(condition.update(true, at: at(400)) == false)
        #expect(condition.update(false, at: at(500)) == false)
        #expect(condition.update(true, at: at(600)) == false)
        #expect(condition.update(true, at: at(900)) == true)
    }
}

@Suite struct MenuBarFigureTests {
    @Test func freeSpaceShowsOnlyWhenRunningOut() {
        #expect(MenuBarFigure.shown(freeBytes: 19_999_999_999, chosen: []) == [.freeSpace, .cpu])
        #expect(MenuBarFigure.shown(freeBytes: 20_000_000_000, chosen: []) == [.cpu])
    }

    @Test func chosenFiguresFollowCPUInAFixedOrder() {
        let chosen = MenuBarFigure.chosen("temperature,cpu,freeSpace,bogus,memory")
        #expect(MenuBarFigure.shown(freeBytes: 100_000_000_000, chosen: chosen) == [.cpu, .memory, .temperature])
    }

    @Test func memoryAndTemperatureAreOnUntilTurnedOff() {
        #expect(MenuBarFigure.chosen(MenuBarFigure.defaultChoice) == [.memory, .temperature])
    }
}
