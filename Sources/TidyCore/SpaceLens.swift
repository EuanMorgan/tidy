import Foundation
import Synchronization

/// A folder or file in a Space Lens map. Read-only once `SpaceLens.map` returns it.
public final class FileNode: Identifiable, @unchecked Sendable {
    public let url: URL
    public let isDirectory: Bool
    public fileprivate(set) var size: Int64
    public fileprivate(set) var children: [FileNode] = []
    /// Cloned files counted in `size` until the whole map is read and their copies are known. A file holds its own,
    /// and a folder holds those of every file inside it that has no folder node of its own.
    fileprivate var clones: [CloneLedger.Clone] = []

    init(url: URL, isDirectory: Bool, size: Int64) {
        self.url = url
        self.isDirectory = isDirectory
        self.size = size
    }

    public var id: URL { url }
    public var name: String { url.lastPathComponent }

    /// Space taken by files too small to show on their own.
    public var otherSize: Int64 { max(0, size - children.reduce(0) { $0 + $1.size }) }
}

public enum SpaceLens {
    /// The space in use on the startup disk, counting every volume on it. A map of "/" shows less, because macOS
    /// keeps its swap, recovery and startup files on volumes of their own and stops Tidy reading some folders.
    public static func usedOnStartupDisk() -> Int64? {
        var info = statfs()
        guard statfs("/", &info) == 0 else { return nil }
        return Int64(info.f_blocks - info.f_bfree) * Int64(info.f_bsize)
    }

    /// Builds a size map of a folder. To keep memory flat on millions of files, a file gets its own node only from
    /// `minimumNodeSize` up, each folder keeps its largest `maximumChildren` children, and smaller space is counted
    /// in the parent's size. Space that cloned files share is split evenly between the copies in the map, so the
    /// sizes add up to what the folder takes on disk.
    public static func map(_ root: URL, reporter: ScanReporter, minimumNodeSize: Int64 = 1 << 20, maximumChildren: Int = 60) async -> FileNode {
        var info = stat()
        guard lstat(root.path, &info) == 0 else { return FileNode(url: root, isDirectory: true, size: 0) }
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            let size = Int64(info.st_blocks) * 512
            reporter.visited(root.path)
            reporter.found(size)
            return FileNode(url: root, isDirectory: false, size: size)
        }

        struct Folder {
            var files = 0
            var fileBytes: Int64 = 0
            var children: [FileNode] = []
            var clones: [CloneLedger.Clone] = []
            /// Clones handed up by folders that got no node, which the ledger has already counted.
            var inheritedClones: [CloneLedger.Clone] = []
        }
        let ledger = CloneLedger()
        let walk = ParallelWalk<Folder> { _, _ in Folder() }
        walk.file = { node, file in
            node.folder.files += 1
            node.folder.fileBytes += file.allocated
            if let clone = file.clone { node.folder.clones.append(clone) }
            if file.allocated >= minimumNodeSize {
                let child = FileNode(url: URL(fileURLWithPath: node.path(of: String(cString: file.name))), isDirectory: false, size: file.allocated)
                child.clones = file.clone.map { [$0] } ?? []
                node.folder.children.append(child)
            }
        }
        // Subfolders finish on different threads, and each adds itself to the same parent.
        let attaching = Mutex(())
        walk.leave = { node in
            reporter.visited(node.folder.files, in: node.path)
            reporter.found(node.folder.fileBytes)
            ledger.record(node.folder.clones)
            node.folder.children.sort(by: FileNode.largestFirst)
            if node.folder.children.count > maximumChildren {
                let dropped = node.folder.children[maximumChildren...]
                node.folder.inheritedClones += dropped.flatMap(\.folderClones)
                node.folder.children.removeLast(dropped.count)
            }
            guard let parent = node.parent else { return }
            let clones = node.folder.clones + node.folder.inheritedClones
            guard node.size >= minimumNodeSize else {
                if !clones.isEmpty { attaching.withLock { _ in parent.folder.inheritedClones += clones } }
                return
            }
            let finished = FileNode(url: URL(fileURLWithPath: node.path, isDirectory: true), isDirectory: true, size: node.size)
            finished.children = node.folder.children
            finished.clones = clones
            attaching.withLock { _ in parent.folder.children.append(finished) }
        }
        let map = FileNode(url: root, isDirectory: true, size: 0)
        // Nodes are named by the folder's real path, as FileManager's listings are, so `/tmp/x` holds `/private/tmp/x/…`.
        let realPath = realpath(root.path, nil)
        defer { free(realPath) }
        if let realPath, let top = walk.run(String(cString: realPath), Folder()) {
            map.size = top.size
            map.children = top.folder.children
            map.clones = top.folder.clones + top.folder.inheritedClones
            map.settle(ledger, minimumNodeSize: minimumNodeSize)
        }
        return map
    }
}

extension FileNode {
    // Folders finish in a different order each run, so equal sizes need a second key to keep the same ones.
    fileprivate static func largestFirst(_ a: FileNode, _ b: FileNode) -> Bool {
        (b.size, a.name) < (a.size, b.name)
    }

    /// Every clone in a folder and below it. A file's clone is already in its folder's list.
    fileprivate var folderClones: [CloneLedger.Clone] {
        isDirectory ? clones + children.flatMap(\.folderClones) : []
    }

    /// Takes off the space counted once per copy of a cloned file, here and below. Returns what came off a folder.
    @discardableResult
    fileprivate func settle(_ ledger: CloneLedger, minimumNodeSize: Int64) -> Int64 {
        var overcount = ledger.overcount(clones, whenRemoved: false)
        clones = []
        for child in children {
            let below = child.settle(ledger, minimumNodeSize: minimumNodeSize)
            if child.isDirectory { overcount += below }
        }
        size -= overcount
        children.removeAll { $0.size < minimumNodeSize }
        children.sort(by: FileNode.largestFirst)
        return isDirectory ? overcount : 0
    }
}

extension FileNode {
    /// Takes a node out of the map after it moved to the Trash, so the map stays right without a rescan.
    /// `ancestors` runs from the root down to the node's parent.
    public static func detach(_ node: FileNode, ancestors: [FileNode]) {
        guard let parent = ancestors.last, parent.children.contains(where: { $0 === node }) else { return }
        parent.children.removeAll { $0 === node }
        for ancestor in ancestors { ancestor.size -= node.size }
    }
}
