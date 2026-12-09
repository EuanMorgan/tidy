import Foundation

/// One kind of junk: where it lives, how its items are listed, and whether Tidy ticks them by default.
struct JunkSource {
    enum Listing {
        /// Each child of the folder is one item, such as one app's cache folder.
        case children(excluding: Set<String> = [])
        /// Children with one of these extensions, last changed over a day ago so a download still running is left alone.
        case staleDownloads(extensions: Set<String>)
        /// The folder is one item.
        case whole
    }

    let folder: String
    let listing: Listing
    let isRecommended: Bool
}

struct JunkCategory {
    let id: String
    let title: String
    let summary: String
    let symbol: String
    var disposal: Disposal = .delete
    var isAutomatic = false
    let sources: [JunkSource]
}

public enum JunkScanner {
    /// Caches that sync or sign-in services keep their state in. Removing them can log the user out or force a long re-sync.
    static let protectedCaches: Set<String> = [
        "CloudKit", "com.apple.bird", "com.apple.akd", "com.apple.ap.adprivacyd", "com.apple.containermanagerd",
        "com.apple.HomeKit", "FamilyCircle", "com.apple.nsurlsessiond", "com.apple.amsengagementd", "dev.tidy.Tidy",
        // JetBrains keeps Local History here, which can be the only copy of unsaved work.
        "JetBrains",
    ]

    static let systemCategories = ["caches", "logs", "downloads", "mail"]
    static let developerCategories = ["xcode", "developer"]

    static let categories: [JunkCategory] = [
        JunkCategory(
            id: "caches", title: "App caches",
            summary: "Files apps keep to load faster. Apps rebuild them when needed.",
            symbol: "shippingbox",
            isAutomatic: true,
            sources: [JunkSource(folder: "Library/Caches", listing: .children(excluding: protectedCaches), isRecommended: true)]
        ),
        JunkCategory(
            id: "logs", title: "Logs",
            summary: "Records apps write while they run. Useful for debugging, safe to remove.",
            symbol: "doc.plaintext",
            isAutomatic: true,
            sources: [JunkSource(folder: "Library/Logs", listing: .children(), isRecommended: true)]
        ),
        JunkCategory(
            id: "xcode", title: "Xcode data",
            summary: "Build products and simulator caches. Device support files download again when you plug in a device.",
            symbol: "hammer",
            isAutomatic: true,
            sources: [
                JunkSource(folder: "Library/Developer/Xcode/DerivedData", listing: .children(), isRecommended: true),
                JunkSource(folder: "Library/Developer/CoreSimulator/Caches", listing: .whole, isRecommended: true),
                JunkSource(folder: "Library/Developer/Xcode/iOS DeviceSupport", listing: .children(), isRecommended: false),
                JunkSource(folder: "Library/Developer/Xcode/watchOS DeviceSupport", listing: .children(), isRecommended: false),
                JunkSource(folder: "Library/Developer/Xcode/macOS DeviceSupport", listing: .children(), isRecommended: false),
            ]
        ),
        JunkCategory(
            id: "developer", title: "Developer caches",
            summary: "Package downloads kept by npm, Gradle, Cargo, Bun and pnpm. They download again on the next install.",
            symbol: "terminal",
            isAutomatic: true,
            sources: [".npm/_cacache", ".cargo/registry/cache", ".bun/install/cache", "Library/pnpm/store"]
                .map { JunkSource(folder: $0, listing: .whole, isRecommended: true) }
                // Gradle locks this cache during builds, so it isn't ticked by default.
                + [JunkSource(folder: ".gradle/caches", listing: .whole, isRecommended: false)]
        ),
        JunkCategory(
            id: "downloads", title: "Unfinished downloads",
            summary: "Downloads that stopped part way and haven't changed in over a day. They go to the Trash.",
            symbol: "arrow.down.circle.dotted",
            disposal: .moveToTrash,
            sources: [JunkSource(folder: "Downloads", listing: .staleDownloads(extensions: ["crdownload", "download", "part", "partial", "opdownload"]), isRecommended: true)]
        ),
        JunkCategory(
            id: "mail", title: "Mail attachments",
            summary: "Copies Mail saves when you open an attachment. If you edited one, the edit lives only here, so they go to the Trash.",
            symbol: "paperclip",
            disposal: .moveToTrash,
            sources: [JunkSource(folder: "Library/Containers/com.apple.mail/Data/Library/Mail Downloads", listing: .children(), isRecommended: false)]
        ),
    ]

    public static func scan(_ locations: Locations, reporter: ScanReporter) -> [CleanupGroup] {
        scan(locations, categories: systemCategories, reporter: reporter)
    }

    /// Caches Smart Scan can clean without asking: the system junk plus Xcode data and package manager caches.
    public static func scanEverything(_ locations: Locations, reporter: ScanReporter) -> [CleanupGroup] {
        scan(locations, categories: systemCategories + developerCategories, reporter: reporter)
    }

    static func scan(_ locations: Locations, categories ids: [String], reporter: ScanReporter) -> [CleanupGroup] {
        categories.filter { ids.contains($0.id) }.compactMap { category in
            let items = category.sources.flatMap { items(for: $0, in: locations, reporter: reporter) }
            guard !items.isEmpty else { return nil }
            return CleanupGroup(id: category.id, title: category.title, summary: category.summary, symbol: category.symbol, disposal: category.disposal, items: items, isAutomatic: category.isAutomatic)
        }
    }

    public static func scanTrash(_ locations: Locations, reporter: ScanReporter) -> [CleanupGroup] {
        let source = JunkSource(folder: ".Trash", listing: .children(), isRecommended: true)
        let items = items(for: source, in: locations, reporter: reporter)
        guard !items.isEmpty else { return [] }
        return [CleanupGroup(id: "trash", title: "Trash", summary: "Files you've already thrown away. Emptying the Trash frees their space.", symbol: "trash", disposal: .delete, items: items)]
    }

    private static func items(for source: JunkSource, in locations: Locations, reporter: ScanReporter) -> [CleanupItem] {
        let folder = locations.inHome(source.folder)
        let candidates: [URL]
        switch source.listing {
        case .whole:
            candidates = FileManager.default.fileExists(atPath: folder.path) ? [folder] : []
        case .children(let excluded):
            let children = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            candidates = children.filter { !excluded.contains($0.lastPathComponent) && $0.lastPathComponent != ".DS_Store" }
        case .staleDownloads(let extensions):
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isPackageKey]
            let children = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
            let dayAgo = Date.now.addingTimeInterval(-86_400)
            candidates = children.filter { child in
                guard extensions.contains(child.pathExtension.lowercased()), let values = try? child.resourceValues(forKeys: keys) else { return false }
                // Safari's .download is a package. Any other folder with one of these names is the user's, not a download.
                let isDownload = values.isRegularFile == true || values.isPackage == true
                return isDownload && (values.contentModificationDate ?? .now) < dayAgo
            }
        }
        return candidates.compactMap { url in
            if Task.isCancelled { return nil }
            reporter.visited(url.path)
            let size = FileWalker.allocatedSize(of: url)
            guard size > 0 else { return nil }
            reporter.found(size)
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return CleanupItem(url: url, size: size, date: modified, isRecommended: source.isRecommended)
        }
    }
}
