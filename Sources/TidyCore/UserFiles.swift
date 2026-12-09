import Foundation

/// The files a person made or downloaded: everything in the home folder except Library, hidden folders,
/// the Trash, the insides of packages such as apps and photo libraries, and git repositories. Files in a repo
/// belong to git, so removing one breaks the checkout; the Developer module handles repos instead.
public enum UserFiles {
    public static func walk(_ locations: Locations, reporter: ScanReporter, _ visit: (FileEntry) -> Void) {
        FileWalker.walk(locations.home) { event in
            switch event {
            case .enterDirectory(let entry):
                guard entry.depth > 0 else { return .proceed }
                if entry.name.hasPrefix(".") || (entry.depth == 1 && entry.name == "Library") || isPackage(entry)
                    || FileManager.default.fileExists(atPath: entry.path + "/.git") {
                    return .skipDescendants
                }
                return .proceed
            case .file(let entry):
                reporter.visited(entry.path)
                if !entry.name.hasPrefix(".") { visit(entry) }
                return .proceed
            case .exitDirectory:
                return .proceed
            }
        }
    }

    private static func isPackage(_ entry: FileEntry) -> Bool {
        guard !(entry.name as NSString).pathExtension.isEmpty else { return false }
        return (try? entry.url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
    }
}

public enum LargeFileScanner {
    struct Kind {
        let id: String
        let title: String
        let symbol: String
        let extensions: Set<String>
    }

    static let kinds: [Kind] = [
        Kind(id: "video", title: "Videos", symbol: "film", extensions: ["mov", "mp4", "m4v", "mkv", "avi", "webm", "mts", "braw", "prores"]),
        Kind(id: "installers", title: "Disk images and installers", symbol: "opticaldiscdrive", extensions: ["dmg", "iso", "pkg", "img", "xip", "ipsw", "vmdk", "qcow2", "utm"]),
        Kind(id: "archives", title: "Archives", symbol: "doc.zipper", extensions: ["zip", "tar", "gz", "tgz", "rar", "7z", "bz2", "xz", "zst"]),
        Kind(id: "audio", title: "Audio", symbol: "waveform", extensions: ["wav", "aif", "aiff", "flac", "mp3", "m4a", "caf"]),
        Kind(id: "images", title: "Images", symbol: "photo", extensions: ["psd", "psb", "tif", "tiff", "raw", "dng", "cr2", "cr3", "nef", "arw", "heic", "png", "jpg", "jpeg"]),
    ]

    public static func scan(_ locations: Locations, minimumSize: Int64, reporter: ScanReporter) -> [CleanupGroup] {
        var byKind: [String: [CleanupItem]] = [:]
        UserFiles.walk(locations, reporter: reporter) { entry in
            guard entry.allocatedSize >= minimumSize else { return }
            reporter.found(entry.allocatedSize)
            let ext = (entry.name as NSString).pathExtension.lowercased()
            let kind = kinds.first { $0.extensions.contains(ext) }?.id ?? "other"
            byKind[kind, default: []].append(
                CleanupItem(url: entry.url, size: entry.allocatedSize, date: max(entry.modified, entry.accessed), isRecommended: false)
            )
        }
        let other = Kind(id: "other", title: "Other files", symbol: "doc", extensions: [])
        return (kinds + [other]).compactMap { kind in
            guard let items = byKind[kind.id] else { return nil }
            return CleanupGroup(id: kind.id, title: kind.title, summary: "", symbol: kind.symbol, disposal: .moveToTrash, items: items)
        }
    }
}
