import Foundation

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
        return await mapInParallel(root, device: info.st_dev, levelsLeft: 2, reporter: reporter, minimumNodeSize: minimumNodeSize, maximumChildren: maximumChildren)
    }

    /// Maps the top levels one folder per task, so a large home folder is read on every core,
    /// then hands each deeper folder to a single fts walk.
    static func mapInParallel(_ url: URL, device: dev_t, levelsLeft: Int, reporter: ScanReporter, minimumNodeSize: Int64, maximumChildren: Int) async -> FileNode {
        guard !Task.isCancelled else { return FileNode(url: url, isDirectory: true, size: 0) }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return FileNode(url: url, isDirectory: false, size: 0) }
        let size = Int64(info.st_blocks) * 512
        guard (info.st_mode & S_IFMT) == S_IFDIR else {
            reporter.visited(url.path)
            reporter.found(size)
            return FileNode(url: url, isDirectory: false, size: size)
        }
        guard info.st_dev == device else { return FileNode(url: url, isDirectory: true, size: 0) }
        guard levelsLeft > 0 else {
            return mapSequentially(url, reporter: reporter, minimumNodeSize: minimumNodeSize, maximumChildren: maximumChildren)
        }
        let node = FileNode(url: url, isDirectory: true, size: size)
        let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        await withTaskGroup(of: FileNode.self) { group in
            for child in children {
                group.addTask {
                    await mapInParallel(child, device: device, levelsLeft: levelsLeft - 1, reporter: reporter, minimumNodeSize: minimumNodeSize, maximumChildren: maximumChildren)
                }
            }
            for await child in group {
                node.size += child.size
                if child.size >= minimumNodeSize { node.children.append(child) }
            }
        }
        node.children.sort { $0.size > $1.size }
        if node.children.count > maximumChildren { node.children.removeLast(node.children.count - maximumChildren) }
        return node
    }

    static func mapSequentially(_ root: URL, reporter: ScanReporter, minimumNodeSize: Int64, maximumChildren: Int) -> FileNode {
        var stack: [FileNode] = []
        var result = FileNode(url: root, isDirectory: true, size: 0)
        FileWalker.walk(root) { event in
            switch event {
            case .enterDirectory(let entry):
                stack.append(FileNode(url: entry.url, isDirectory: true, size: entry.allocatedSize))
            case .file(let entry):
                reporter.visited(entry.path)
                reporter.found(entry.allocatedSize)
                guard let parent = stack.last else {
                    result = FileNode(url: entry.url, isDirectory: false, size: entry.allocatedSize)
                    break
                }
                parent.size += entry.allocatedSize
                if entry.allocatedSize >= minimumNodeSize {
                    parent.children.append(FileNode(url: entry.url, isDirectory: false, size: entry.allocatedSize))
                }
            case .exitDirectory:
                guard let finished = stack.popLast() else { break }
                finished.children.sort { $0.size > $1.size }
                if finished.children.count > maximumChildren { finished.children.removeLast(finished.children.count - maximumChildren) }
                if let parent = stack.last {
                    parent.size += finished.size
                    if finished.size >= minimumNodeSize { parent.children.append(finished) }
                } else {
                    result = finished
                }
            }
            return .proceed
        }
        return result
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
