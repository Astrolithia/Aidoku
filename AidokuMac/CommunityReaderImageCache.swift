nonisolated enum CommunityReaderCacheLimit: Int, CaseIterable {
    case mib512 = 512
    case gib1 = 1024
    case gib2 = 2048
    case gib5 = 5120

    var bytes: Int { rawValue * 1024 * 1024 }

    var title: String {
        switch self {
        case .mib512: "512 MiB"
        case .gib1: "1 GiB"
        case .gib2: "2 GiB"
        case .gib5: "5 GiB"
        }
    }
}

/// A byte-budgeted in-memory cache. Reading an entry never changes its insertion order.
nonisolated struct CommunityReaderImageCache<Key: Hashable, Value> {
    private struct Entry {
        let value: Value
        let bytes: Int
    }

    private var entries: [Key: Entry] = [:]
    private var oldestFirst: [Key] = []
    private(set) var totalBytes = 0
    private(set) var byteLimit: Int

    init(byteLimit: Int) { self.byteLimit = max(0, byteLimit) }

    subscript(key: Key) -> Value? { entries[key]?.value }

    mutating func setByteLimit(_ limit: Int) {
        byteLimit = max(0, limit)
        trim(to: byteLimit)
    }

    mutating func insert(_ value: Value, for key: Key, bytes: Int) {
        guard bytes > 0, bytes <= byteLimit, entries[key] == nil else { return }
        trim(to: byteLimit - bytes)
        entries[key] = Entry(value: value, bytes: bytes)
        oldestFirst.append(key)
        totalBytes += bytes
    }

    mutating func retain(where keep: (Key) -> Bool) {
        oldestFirst = oldestFirst.filter { key in
            if keep(key) { return true }
            totalBytes -= entries.removeValue(forKey: key)?.bytes ?? 0
            return false
        }
    }

    private mutating func trim(to limit: Int) {
        var removedCount = 0
        for key in oldestFirst {
            guard totalBytes > limit else { break }
            totalBytes -= entries.removeValue(forKey: key)?.bytes ?? 0
            removedCount += 1
        }
        oldestFirst.removeFirst(removedCount)
    }
}
