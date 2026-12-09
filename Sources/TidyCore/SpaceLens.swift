import Foundation
import Synchronization

/// A folder or file in a Space Lens map. Read-only once `SpaceLens.map` returns it.
public final class FileNode: Identifiable, @unchecked Sendable {
    public let url: URL
    public let isDirectory: Bool
    public fileprivate(set) var size: Int64
    public fileprivate(set) var children: [FileNode] = []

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
    /// Builds a size map of a folder. To keep memory flat on millions of files, a file gets its own node only from
    /// `minimumNodeSize` up, each folder keeps its largest `maximumChildren` children, and smaller space is counted
    /// in the parent's size.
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
        }
        let walk = ParallelWalk<Folder> { _, _ in Folder() }
        walk.file = { node, name, size in
            node.folder.files += 1
            node.folder.fileBytes += size
            if size >= minimumNodeSize {
                node.folder.children.append(FileNode(url: URL(fileURLWithPath: node.path + "/" + String(cString: name)), isDirectory: false, size: size))
            }
        }
        // Subfolders finish on different threads, and each adds itself to the same parent.
        let attaching = Mutex(())
        walk.leave = { node in
            reporter.visited(node.folder.files, in: node.path)
            reporter.found(node.folder.fileBytes)
            // Folders finish in a different order each run, so equal sizes need a second key to keep the same ones.
            node.folder.children.sort { ($1.size, $0.name) < ($0.size, $1.name) }
            if node.folder.children.count > maximumChildren { node.folder.children.removeLast(node.folder.children.count - maximumChildren) }
            guard let parent = node.parent, node.size >= minimumNodeSize else { return }
            let finished = FileNode(url: URL(fileURLWithPath: node.path, isDirectory: true), isDirectory: true, size: node.size)
            finished.children = node.folder.children
            attaching.withLock { _ in parent.folder.children.append(finished) }
        }
        let map = FileNode(url: root, isDirectory: true, size: 0)
        // Nodes are named by the folder's real path, as FileManager's listings are, so `/tmp/x` holds `/private/tmp/x/…`.
        let realPath = realpath(root.path, nil)
        defer { free(realPath) }
        if let realPath, let top = walk.run(String(cString: realPath), Folder()) {
            map.size = top.size
            map.children = top.folder.children
        }
        return map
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
