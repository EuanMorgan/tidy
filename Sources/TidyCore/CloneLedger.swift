import Synchronization

/// Counts how many copies of each cloned file a scan saw. A clone and its original report the same full size
/// while holding one set of blocks on disk, so adding their sizes up counts that space once per copy.
final class CloneLedger: Sendable {
    struct Clone: Sendable {
        let id: UInt64
        let bytes: Int64
        /// Every copy on the volume, whether the scan reads it or not.
        let copies: Int
    }

    private let seen = Mutex([UInt64: Int]())

    func record(_ clones: [Clone]) {
        guard !clones.isEmpty else { return }
        seen.withLock { seen in
            for clone in clones { seen[clone.id, default: 0] += 1 }
        }
    }

    /// The bytes to take off the summed sizes of `clones` so each cloned file's space is split evenly between the
    /// copies the scan saw. With `whenRemoved`, a file with a copy the scan never saw counts for nothing, because
    /// that copy still holds the space after everything the scan found is gone.
    func overcount(_ clones: [Clone], whenRemoved: Bool) -> Int64 {
        guard !clones.isEmpty else { return 0 }
        return seen.withLock { seen in
            clones.reduce(0) { total, clone in
                let copiesSeen = max(1, seen[clone.id] ?? 1)
                if whenRemoved, copiesSeen < clone.copies { return total + clone.bytes }
                return total + clone.bytes - clone.bytes / Int64(copiesSeen)
            }
        }
    }
}
