import CryptoKit
import Foundation

public enum DuplicateFinder {
    /// Groups files with identical contents. Files are compared by size, then by a hash of their first 64 KB,
    /// then by a hash of the whole file, so most files are never read in full.
    /// In each set Tidy keeps the oldest copy and ticks the rest.
    public static func scan(_ locations: Locations, minimumSize: Int64, reporter: ScanReporter) -> [CleanupGroup] {
        var bySize: [Int64: [FileEntry]] = [:]
        var seen: Set<FileID> = []
        UserFiles.walk(locations, reporter: reporter) { entry in
            guard entry.allocatedSize >= minimumSize, seen.insert(entry.fileID).inserted else { return }
            bySize[logicalSize(entry), default: []].append(entry)
        }

        let candidates = bySize.values.filter { $0.count > 1 }
        let sets = candidates
            .flatMap { split($0, by: { digest(of: $0.url, limit: 64 * 1024, expectedSize: logicalSize($0)) }) }
            .flatMap { split($0, by: { digest(of: $0.url, limit: nil, expectedSize: logicalSize($0)) }) }

        return sets
            .map { copies in
                let ordered = copies.sorted { ($0.created, $0.path.count) < ($1.created, $1.path.count) }
                let keeper = ordered[0]
                let items = ordered.map { copy in
                    CleanupItem(url: copy.url, name: copy.url.deletingLastPathComponent().path, size: copy.allocatedSize, date: copy.created, isRecommended: copy.path != keeper.path)
                }
                reporter.found(items.dropFirst().reduce(0) { $0 + $1.size })
                return CleanupGroup(id: keeper.path, title: keeper.name, summary: "\(copies.count) copies", symbol: "doc.on.doc", disposal: .moveToTrash, items: items, keepsOne: true)
            }
            .sorted { wastedSpace($0) > wastedSpace($1) }
    }

    private static func wastedSpace(_ set: CleanupGroup) -> Int64 {
        set.size - (set.items.first?.size ?? 0)
    }

    private static func logicalSize(_ entry: FileEntry) -> Int64 {
        let size = try? entry.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return Int64(size ?? 0)
    }

    private static func split(_ entries: [FileEntry], by key: (FileEntry) -> Data?) -> [[FileEntry]] {
        guard !Task.isCancelled else { return [] }
        var groups: [Data: [FileEntry]] = [:]
        for entry in entries {
            guard let digest = key(entry) else { continue }
            groups[digest, default: []].append(entry)
        }
        return groups.values.filter { $0.count > 1 }
    }

    /// Returns nil when the read fails or comes up short, so two files that both failed part way never match.
    private static func digest(of url: URL, limit: Int?, expectedSize: Int64) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        let wanted = min(Int64(limit ?? .max), expectedSize)
        var read: Int64 = 0
        while read < wanted {
            if Task.isCancelled { return nil }
            guard let chunk = try? handle.read(upToCount: Int(min(1 << 20, wanted - read))), !chunk.isEmpty else { return nil }
            hasher.update(data: chunk)
            read += Int64(chunk.count)
        }
        return Data(hasher.finalize())
    }
}
