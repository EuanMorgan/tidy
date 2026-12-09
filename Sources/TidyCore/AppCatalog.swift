import Foundation

public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: URL { url }
    public let url: URL
    public let name: String
    public let bundleID: String
    public let version: String?
    public let size: Int64
    public let lastUsed: Date?
}

public enum AppCatalog {
    /// Apps in the Applications folders and one folder below them. Apple's own apps are left out, because macOS reinstalls them.
    public static func installedApps(_ locations: Locations, reporter: ScanReporter) -> [InstalledApp] {
        let fm = FileManager.default
        let bundles = locations.applicationFolders.flatMap { folder -> [URL] in
            let children = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return children.flatMap { child -> [URL] in
                if child.pathExtension == "app" { return [child] }
                let nested = (try? fm.contentsOfDirectory(at: child, includingPropertiesForKeys: nil)) ?? []
                return nested.filter { $0.pathExtension == "app" }
            }
        }
        return bundles.compactMap { url in
            guard !Task.isCancelled, let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier, !bundleID.hasPrefix("com.apple.") else { return nil }
            reporter.visited(url.path)
            let info = bundle.infoDictionary ?? [:]
            let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent
            let size = FileWalker.allocatedSize(of: url)
            reporter.found(size)
            let lastUsed = (try? url.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate
            return InstalledApp(url: url, name: name, bundleID: bundleID, version: info["CFBundleShortVersionString"] as? String, size: size, lastUsed: lastUsed)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Folders in Library that hold an app's settings, caches and data.
    static let leftoverFolders = [
        "Library/Application Support", "Library/Caches", "Library/Preferences", "Library/Containers", "Library/Group Containers",
        "Library/Saved Application State", "Library/Logs", "Library/HTTPStorages", "Library/WebKit", "Library/Cookies",
        "Library/LaunchAgents", "Library/Application Scripts", "Library/Preferences/ByHost",
    ]

    static let idSuffixes = ["", ".plist", ".savedstate", ".binarycookies"]

    /// ByHost preferences are named "<bundle id>.<hardware UUID>.plist".
    static func isByHostPreference(_ name: String, id: String) -> Bool {
        guard name.hasPrefix(id + "."), name.hasSuffix(".plist") else { return false }
        let middle = name.dropFirst(id.count + 1).dropLast(".plist".count)
        return !middle.isEmpty && !middle.contains(".")
    }

    /// Matches the exact bundle identifier, alone or with a known file suffix, so com.acme.Editor never claims
    /// com.acme.Editor.Pro's files. A folder that only shares the app's name is listed but not ticked, since another
    /// app may use the same name. Names under four letters are never matched by name.
    public static func leftovers(for app: InstalledApp, _ locations: Locations) -> [CleanupItem] {
        let id = app.bundleID.lowercased()
        let name = app.name.lowercased()
        let fm = FileManager.default
        return leftoverFolders.flatMap { folder -> [CleanupItem] in
            let children = (try? fm.contentsOfDirectory(at: locations.inHome(folder), includingPropertiesForKeys: nil)) ?? []
            return children.compactMap { child in
                let candidate = child.lastPathComponent.lowercased()
                let matchesID = idSuffixes.contains { candidate == id + $0 }
                    || (folder.hasSuffix("Group Containers") && candidate.hasSuffix("." + id))
                    || (folder.hasSuffix("ByHost") && isByHostPreference(candidate, id: id))
                let matchesName = name.count >= 4 && (candidate == name || candidate == name + ".savedstate")
                guard matchesID || matchesName else { return nil }
                return CleanupItem(url: child, name: "\(folder.replacingOccurrences(of: "Library/", with: ""))/\(child.lastPathComponent)", size: FileWalker.allocatedSize(of: child), isRecommended: matchesID)
            }
        }
    }
}
