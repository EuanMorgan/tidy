import Darwin
import Foundation
import Synchronization

/// Reads a tree on several threads, asking the kernel for a whole folder's names, sizes and dates at once, which is
/// several times faster than fts on a large tree. It keeps `FileWalker.walk`'s rules: it never follows symlinks or
/// crosses onto another volume, it counts allocated blocks, and a folder it can't read counts as empty.
///
/// `Folder` is the caller's own state for one folder. `file` and `enter` for one folder run on one thread, and
/// `leave` runs after every `leave` below it, so a folder's state needs no lock. Different folders run at once.
final class ParallelWalk<Folder>: @unchecked Sendable {
    final class Node {
        let path: String
        let parent: Node?
        /// The folder's own blocks and its files, plus each subfolder once that subfolder is finished.
        fileprivate(set) var size: Int64
        /// The newest change in the same set, in seconds since 1970.
        fileprivate(set) var newest: TimeInterval
        var folder: Folder
        /// One until the folder is listed, plus one for each subfolder still being read.
        fileprivate var unfinished = 1

        fileprivate init(path: String, parent: Node?, size: Int64, newest: TimeInterval, folder: Folder) {
            self.path = path
            self.parent = parent
            self.size = size
            self.newest = newest
            self.folder = folder
        }

        /// The path of an entry in this folder. The disk's top folder already ends in a slash.
        func path(of name: String) -> String {
            path == "/" ? "/" + name : path + "/" + name
        }
    }

    /// An entry that isn't a folder.
    struct File {
        let name: UnsafePointer<CChar>
        let allocated: Int64
        /// The same number for every clone of one file. An edited clone gets a new one.
        let cloneID: UInt64
        /// How many files on the volume are unedited clones of this one, itself included. They all hold one set of blocks.
        let copies: Int

        var clone: CloneLedger.Clone? { copies > 1 ? .init(id: cloneID, bytes: allocated, copies: copies) : nil }
    }

    /// Called for each entry that isn't a folder.
    var file: (Node, File) -> Void = { _, _ in }
    /// Called for each subfolder once its parent's files have all been seen. Returning nil leaves the subfolder
    /// unread and out of its parent's size.
    private let enter: (Node, String) -> Folder?
    /// Called once a folder and everything below it has been read.
    var leave: (Node) -> Void = { _ in }

    private let lock = NSCondition()
    private var waiting: [Node] = []
    private var busy = 0
    private let stopped = Atomic(false)
    private let missedAFolder = Atomic(false)

    /// False when a folder couldn't be opened or the walk was cancelled, so the size and newest change are only a floor.
    var isComplete: Bool { !missedAFolder.load(ordering: .relaxed) && !stopped.load(ordering: .relaxed) }

    init(enter: @escaping (Node, String) -> Folder?) {
        self.enter = enter
    }

    /// Returns the root once everything below it has been read, or as far as the walk got when the task was
    /// cancelled. Nil when `root` isn't a folder.
    func run(_ root: String, _ folder: Folder, threads: Int = 8) -> Node? {
        var info = stat()
        guard lstat(root, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        let node = Node(path: root, parent: nil, size: Int64(info.st_blocks) * 512, newest: Self.seconds(info.st_mtimespec), folder: folder)
        waiting = [node]
        // The calling thread works too, because it is the only one that can see the task being cancelled. It never
        // waits for a helper to start: when every thread of the pool is itself blocked in a walk, none ever would.
        let queue = DispatchQueue.global(qos: DispatchQoS.QoSClass(rawValue: qos_class_self()) ?? .default)
        for _ in 1..<threads { queue.async { self.work() } }
        work()
        return node
    }

    private func work() {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        var subfolders: [Subfolder] = []
        var previous: Node?
        while let node = next(after: previous) {
            previous = node
            subfolders.removeAll(keepingCapacity: true)
            list(node, buffer, &subfolders)
            let children = subfolders.compactMap { subfolder in
                enter(node, subfolder.name).map {
                    Node(path: node.path(of: subfolder.name), parent: node, size: subfolder.size, newest: subfolder.modified, folder: $0)
                }
            }
            lock.lock()
            node.unfinished += children.count - 1
            let isFinished = node.unfinished == 0
            waiting.append(contentsOf: children)
            if !children.isEmpty { lock.broadcast() }
            lock.unlock()
            if isFinished { finish(node) }
        }
    }

    /// The next folder to read, or nil once none is waiting and no thread is still reading one.
    private func next(after previous: Node?) -> Node? {
        lock.lock()
        defer { lock.unlock() }
        if previous != nil { busy -= 1 }
        while true {
            if Task.isCancelled { stopped.store(true, ordering: .relaxed) }
            if stopped.load(ordering: .relaxed) { waiting.removeAll() }
            if let node = waiting.popLast() {
                busy += 1
                return node
            }
            if busy == 0 {
                lock.broadcast()
                return nil
            }
            // Wakes without a signal too, so a cancelled task is noticed while other threads are busy.
            lock.wait(until: Date(timeIntervalSinceNow: 0.1))
        }
    }

    /// Adds a finished folder to its parent, and the parent to its own parent when that was its last subfolder.
    private func finish(_ finished: Node) {
        var node = finished
        while true {
            leave(node)
            guard let parent = node.parent else { return }
            lock.lock()
            parent.size += node.size
            parent.newest = max(parent.newest, node.newest)
            parent.unfinished -= 1
            let isFinished = parent.unfinished == 0
            lock.unlock()
            guard isFinished else { return }
            node = parent
        }
    }

    private struct Subfolder {
        let name: String
        let size: Int64
        let modified: TimeInterval
    }

    private static var bufferSize: Int { 256 * 1024 }

    private func list(_ node: Node, _ buffer: UnsafeMutableRawPointer, _ subfolders: inout [Subfolder]) {
        let descriptor = open(node.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            missedAFolder.store(true, ordering: .relaxed)
            return
        }
        defer { close(descriptor) }

        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(bitPattern: ATTR_CMN_ERROR) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME)
        request.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS) | attrgroup_t(ATTR_DIR_ALLOCSIZE)
        request.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE)
        // With FSOPT_ATTR_CMN_EXTENDED the fork group carries these two instead of fork attributes. They cost
        // nothing to read, where ATTR_CMNEXT_PRIVATESIZE nearly doubles the time a walk takes.
        request.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID) | attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT)

        var size: Int64 = 0
        var newest = node.newest
        defer {
            node.size += size
            node.newest = newest
        }
        while !stopped.load(ordering: .relaxed) {
            if Task.isCancelled { stopped.store(true, ordering: .relaxed) }
            let count = getattrlistbulk(descriptor, &request, buffer, Self.bufferSize, UInt64(FSOPT_ATTR_CMN_EXTENDED))
            guard count > 0 else { return }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                // Each entry is its length, the set of attributes that follow, then those attributes in the
                // order their bits are defined, each four-byte aligned.
                var field = entry + MemoryLayout<UInt32>.size
                entry += Int(entry.loadUnaligned(as: UInt32.self))
                func read<Value>(_ type: Value.Type) -> Value {
                    defer { field += MemoryLayout<Value>.size }
                    return field.loadUnaligned(as: type)
                }
                let returned = read(attribute_set_t.self)
                func has(_ attribute: Int32, in group: attrgroup_t) -> Bool { group & attrgroup_t(bitPattern: attribute) != 0 }

                let failed = has(ATTR_CMN_ERROR, in: returned.commonattr) && read(UInt32.self) != 0
                guard has(ATTR_CMN_NAME, in: returned.commonattr) else { continue }
                let nameField = field
                let name = (nameField + Int(read(attrreference_t.self).attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                guard !failed, has(ATTR_CMN_OBJTYPE, in: returned.commonattr) else { continue }
                let type = read(fsobj_type_t.self)
                let modified = has(ATTR_CMN_MODTIME, in: returned.commonattr) ? Self.seconds(read(timespec.self)) : 0

                if type == VDIR.rawValue {
                    let isMountPoint = has(ATTR_DIR_MOUNTSTATUS, in: returned.dirattr) && read(UInt32.self) & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0
                    let own = has(ATTR_DIR_ALLOCSIZE, in: returned.dirattr) ? read(off_t.self) : 0
                    if isMountPoint {
                        // Another volume is mounted here. Like fts, count that volume's top folder and stay out of it.
                        var info = stat()
                        guard lstat(node.path(of: String(cString: name)), &info) == 0 else { continue }
                        size += Int64(info.st_blocks) * 512
                        newest = max(newest, Self.seconds(info.st_mtimespec))
                    } else {
                        subfolders.append(Subfolder(name: String(cString: name), size: own, modified: modified))
                    }
                } else {
                    let allocated = has(ATTR_FILE_ALLOCSIZE, in: returned.fileattr) ? read(off_t.self) : 0
                    let cloneID = has(ATTR_CMNEXT_CLONEID, in: returned.forkattr) ? read(UInt64.self) : 0
                    let copies = has(ATTR_CMNEXT_CLONE_REFCNT, in: returned.forkattr) ? Int(read(UInt32.self)) : 1
                    size += allocated
                    newest = max(newest, modified)
                    file(node, File(name: name, allocated: allocated, cloneID: cloneID, copies: copies))
                }
            }
        }
    }

    private static func seconds(_ spec: timespec) -> TimeInterval {
        TimeInterval(spec.tv_sec) + TimeInterval(spec.tv_nsec) / 1_000_000_000
    }
}
