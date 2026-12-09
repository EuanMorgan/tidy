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
        try home.file("Downloads/movie.mov.crdownload")
        try home.file("Downloads/keep.pdf")

        let groups = JunkScanner.scan(home.locations, reporter: ScanReporter())

        #expect(groups.map(\.id) == ["caches", "logs", "downloads"])
        #expect(groups.map { $0.items.map(\.name) } == [["com.acme.app"], ["acme.log"], ["movie.mov.crdownload"]])
        #expect(groups.allSatisfy { $0.disposal == .delete })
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

    @Test func largeFileScanGroupsByKindAndSkipsLibraryAndHiddenFolders() throws {
        let home = try FixtureHome()
        try home.file("Movies/trip.mov", bytes: 3_000_000)
        try home.file("Downloads/tool.dmg", bytes: 3_000_000)
        try home.file("Downloads/notes.txt", bytes: 1000)
        try home.file("Library/big.cache", bytes: 3_000_000)
        try home.file(".hidden/big.bin", bytes: 3_000_000)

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
        try home.file("Library/Application Support/Widgets/other.json")
        let app = InstalledApp(url: home.root.appending(path: "Applications/Widget.app"), name: "Widget", bundleID: "com.acme.Widget", version: nil, size: 0, lastUsed: nil)

        let names = AppCatalog.leftovers(for: app, home.locations).map(\.name).sorted()

        #expect(names == ["Application Support/Widget", "Caches/com.acme.Widget.helper", "Preferences/com.acme.Widget.plist"])
    }

    @Test func spaceLensCountsEveryByteButOnlyKeepsLargeNodes() throws {
        let home = try FixtureHome()
        try home.file("Movies/big.mov", bytes: 2 * 1_048_576)
        for index in 0..<10 { try home.file("Notes/note\(index).txt", bytes: 4096) }

        let map = SpaceLens.map(home.root, reporter: ScanReporter())

        let movies = try #require(map.children.first)
        #expect(map.children.map(\.name) == ["Movies"])
        #expect(movies.children.map(\.name) == ["big.mov"])
        #expect(map.size >= 2 * 1_048_576 + 10 * 4096)
        #expect(map.otherSize >= 10 * 4096)
    }
}

@Suite struct DisposerTests {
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
