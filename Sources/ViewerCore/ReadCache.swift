import Foundation

/// Keeps the last few slow-to-read files in memory, until they change on disk.
package final class ReadCache<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [(key: String, value: Value)] = []

    private let capacity: Int
    package init(capacity: Int = 4) { self.capacity = capacity }

    package func value(for url: URL, make: () -> Value?) -> Value? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        let key = "\(info.st_ino).\(info.st_size).\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec).\(url.path)"
        if let hit = lock.withLock({ kept.first { $0.key == key } }) { return hit.value }
        guard let new = make() else { return nil }
        lock.withLock { kept.append((key, new)); if kept.count > capacity { kept.removeFirst() } }
        return new
    }
}
