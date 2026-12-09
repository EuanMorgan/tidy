import Darwin
import Foundation

public struct FileEntry: Sendable {
    public let path: String
    public let name: String
    public let depth: Int
    public let allocatedSize: Int64
    public let modified: Date
    public let accessed: Date
    public let created: Date
    /// Device and inode together identify hard links, which share their data.
    public let fileID: FileID

    public var url: URL { URL(fileURLWithPath: path) }
}

public struct FileID: Hashable, Sendable {
    let device: Int32
    let inode: UInt64
}

extension FileID {
    /// Nil when nothing is there. A symlink gives the link's identity, not its target's.
    init?(path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        self.init(device: info.st_dev, inode: info.st_ino)
    }
}

public enum WalkEvent {
    case enterDirectory(FileEntry)
    case file(FileEntry)
    case exitDirectory(FileEntry)
}

public enum WalkDecision {
    case proceed
    case skipDescendants
}

/// Walks a tree with fts, in order, for callers that decide folder by folder what to skip. `ParallelWalk` is
/// faster when the order doesn't matter. It never follows symlinks or crosses onto other volumes.
public enum FileWalker {
    public static func walk(_ root: URL, _ visit: (WalkEvent) -> WalkDecision) {
        // FTS_NOCHDIR matters: fts otherwise changes the process-wide working directory, which breaks concurrent walks.
        let options = FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV
        let rootPath = strdup(root.path)
        defer { free(rootPath) }
        var paths: [UnsafeMutablePointer<CChar>?] = [rootPath, nil]
        guard let fts = fts_open(&paths, options, nil) else { return }
        defer { fts_close(fts) }

        var visited = 0
        while let node = fts_read(fts) {
            visited += 1
            if visited % 256 == 0, Task.isCancelled { return }
            let entry = node.pointee
            switch Int32(entry.fts_info) {
            case FTS_D:
                if visit(.enterDirectory(makeEntry(entry))) == .skipDescendants {
                    fts_set(fts, node, FTS_SKIP)
                }
            case FTS_DP, FTS_DNR:
                // An unreadable folder comes back as FTS_DNR after its FTS_D, in place of FTS_DP.
                _ = visit(.exitDirectory(makeEntry(entry)))
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                _ = visit(.file(makeEntry(entry)))
            default:
                continue
            }
        }
    }

    public static func allocatedSize(of url: URL) -> Int64 {
        usage(of: url).size
    }

    /// The space a file or folder takes and the newest change anywhere inside it. The newest change is nil when part
    /// of the folder couldn't be read, since the scheduled clean treats it as proof that nothing changed recently.
    public static func usage(of url: URL) -> (size: Int64, newest: Date?) {
        let walk = ParallelWalk<Void>(enter: { _, _ in () })
        if let folder = walk.run(url.path, ()) {
            return (folder.size, walk.isComplete ? Date(timeIntervalSince1970: folder.newest) : nil)
        }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return (0, nil) }
        return (Int64(info.st_blocks) * 512, date(info.st_mtimespec))
    }

    private static func makeEntry(_ entry: FTSENT) -> FileEntry {
        let path = String(cString: entry.fts_path)
        let stat = entry.fts_statp?.pointee
        return FileEntry(
            path: path,
            name: (path as NSString).lastPathComponent,
            depth: Int(entry.fts_level),
            allocatedSize: stat.map { Int64($0.st_blocks) * 512 } ?? 0,
            modified: stat.map { date($0.st_mtimespec) } ?? .distantPast,
            accessed: stat.map { date($0.st_atimespec) } ?? .distantPast,
            created: stat.map { date($0.st_birthtimespec) } ?? .distantPast,
            fileID: FileID(device: stat?.st_dev ?? 0, inode: stat?.st_ino ?? 0)
        )
    }

    private static func date(_ spec: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(spec.tv_sec) + TimeInterval(spec.tv_nsec) / 1_000_000_000)
    }
}
