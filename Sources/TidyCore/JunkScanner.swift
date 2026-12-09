import Foundation

/// One kind of junk: where it lives, how its items are listed, and whether Tidy ticks them by default.
struct JunkSource {
    enum Listing {
        /// Each child of the folder is one item, such as one app's cache folder.
        case children(excluding: Set<String> = [], extensions: Set<String>? = nil)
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
    let sources: [JunkSource]
}

public enum JunkScanner {
    /// Caches that sync or sign-in services keep their state in. Removing them can log the user out or force a long re-sync.
    static let protectedCaches: Set<String> = [
        "CloudKit", "com.apple.bird", "com.apple.akd", "com.apple.ap.adprivacyd", "com.apple.containermanagerd",
        "com.apple.HomeKit", "FamilyCircle", "com.apple.nsurlsessiond", "com.apple.amsengagementd", "dev.tidy.Tidy",
    ]

    static let categories: [JunkCategory] = [
        JunkCategory(
            id: "caches", title: "App caches",
            summary: "Files apps keep to load faster. Apps rebuild them when needed.",
            symbol: "shippingbox",
            sources: [JunkSource(folder: "Library/Caches", listing: .children(excluding: protectedCaches), isRecommended: true)]
        ),
        JunkCategory(
            id: "logs", title: "Logs",
            summary: "Records apps write while they run. Useful for debugging, safe to remove.",
            symbol: "doc.plaintext",
            sources: [JunkSource(folder: "Library/Logs", listing: .children(), isRecommended: true)]
        ),
        JunkCategory(
            id: "xcode", title: "Xcode data",
            summary: "Build products and simulator caches. Device support files download again when you plug in a device.",
            symbol: "hammer",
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
            sources: [".npm/_cacache", ".gradle/caches", ".cargo/registry/cache", ".bun/install/cache", "Library/pnpm/store"]
                .map { JunkSource(folder: $0, listing: .whole, isRecommended: true) }
        ),
        JunkCategory(
            id: "downloads", title: "Unfinished downloads",
            summary: "Downloads that stopped part way and can't be opened.",
            symbol: "arrow.down.circle.dotted",
            sources: [JunkSource(folder: "Downloads", listing: .children(extensions: ["crdownload", "download", "part", "partial", "opdownload"]), isRecommended: true)]
        ),
        JunkCategory(
            id: "mail", title: "Mail attachments",
            summary: "Copies Mail saves when you open an attachment. The originals stay in your messages.",
            symbol: "paperclip",
            sources: [JunkSource(folder: "Library/Containers/com.apple.mail/Data/Library/Mail Downloads", listing: .children(), isRecommended: true)]
        ),
    ]

    public static func scan(_ locations: Locations, reporter: ScanReporter) -> [CleanupGroup] {
        categories.compactMap { category in
            let items = category.sources.flatMap { items(for: $0, in: locations, reporter: reporter) }
            guard !items.isEmpty else { return nil }
            return CleanupGroup(id: category.id, title: category.title, summary: category.summary, symbol: category.symbol, disposal: .delete, items: items)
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
        case .children(let excluded, let extensions):
            let children = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            candidates = children.filter { child in
                !excluded.contains(child.lastPathComponent)
                    && child.lastPathComponent != ".DS_Store"
                    && (extensions?.contains(child.pathExtension.lowercased()) ?? true)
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
