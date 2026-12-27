import Foundation

/// Finds files by name in a folder tree. Names live in memory only; nothing about them is written to disk.
/// `refresh` re-reads just the folders whose modification time changed, so results are current on every call.
public final class FileIndex: @unchecked Sendable {
    public struct Hit: Sendable, Codable, Equatable {
        public let path: String
        public let isFolder: Bool
        public let size: Int64
        public let modified: Date
    }

    private struct Folder: Sendable {
        var stamp: Int64
        var names: [String] = []
        var folded: [UInt8] = []   // every name, folded for comparison, end to end
        var ends: [Int] = []       // where each folded name stops
        var isFolder: [Bool] = []
        var foldedPath: [UInt8] = []
    }

    public let root: String
    private let lock = NSLock()
    private var folders: [String: Folder] = [:]

    public init(root: URL) { self.root = root.standardizedFileURL.path }

    public var fileCount: Int { lock.withLock { folders.values.reduce(0) { $0 + $1.names.count } } }

    /// Folders that hold machine output or sealed data, never something a person would look for.
    private static let skipped: Set<String> = ["node_modules", "DerivedData", "Pods", "__pycache__"]
    private static let skippedEndings = [".photoslibrary", ".musiclibrary", ".tvlibrary", ".c9r", ".app", ".framework"]

    private func skips(_ name: String, in folder: String) -> Bool {
        Self.skipped.contains(name) || Self.skippedEndings.contains { name.hasSuffix($0) }
            || (name == "Library" && folder == NSHomeDirectory())
    }

    public func refresh() {
        lock.withLock {
            let known = Array(folders.keys)
            let stamps = Self.concurrently(known) { Self.stamp($0) }
            var queue: [String] = folders[root] == nil ? [root] : []
            for (path, stamp) in zip(known, stamps) {
                if stamp == nil { folders[path] = nil } else if stamp != folders[path]?.stamp { queue.append(path) }
            }
            while !queue.isEmpty {
                let batch = queue
                let read = Self.concurrently(batch) { self.scan($0) }
                queue = []
                for (path, folder) in zip(batch, read) {
                    folders[path] = folder
                    guard let folder else { continue }
                    for (name, isFolder) in zip(folder.names, folder.isFolder) where isFolder && !skips(name, in: path) {
                        let child = path == "/" ? "/" + name : path + "/" + name
                        if folders[child] == nil { queue.append(child) }
                    }
                }
            }
        }
    }

    /// Every word must appear in the name or the folder path. Best name match first, then most recent.
    public func search(_ query: String, limit: Int = 50) -> [Hit] {
        let words = query.split(whereSeparator: \.isWhitespace).map { Self.fold(String($0)) }
        guard !words.isEmpty, words.count <= 16, limit > 0 else { return [] }
        let whole = Self.fold(query.trimmingCharacters(in: .whitespaces))
        var found: [(score: Int, path: String, isFolder: Bool)] = []
        lock.withLock {
            for (path, folder) in folders {
                let missing = words.filter { !Self.contains(folder.foldedPath, 0..<folder.foldedPath.count, $0) }
                var start = 0
                for i in folder.names.indices {
                    let range = start..<folder.ends[i]
                    start = folder.ends[i]
                    // At least one word has to be in the name itself, or a folder match would list all its contents.
                    guard missing.allSatisfy({ Self.contains(folder.folded, range, $0) }) else { continue }
                    let inName = missing.count == words.count ? words.count
                        : words.count { Self.contains(folder.folded, range, $0) }
                    guard inName > 0 else { continue }
                    let name = folder.folded[range]
                    let score = name.elementsEqual(whole) ? 0
                        : name.starts(with: whole) ? (name.dropFirst(whole.count).first == 0x2E ? 1 : 2)
                        : inName == words.count ? 3 : 4 + words.count - inName
                    found.append((score, path + "/" + folder.names[i], folder.isFolder[i]))
                }
            }
        }
        found.sort { ($0.score, $0.path.utf8.count, $0.path) < ($1.score, $1.path.utf8.count, $1.path) }
        // Dates need a disk read, so fetch them only for the leading candidates.
        return found.prefix(max(limit * 4, 100)).compactMap { item -> (Int, Hit)? in
            var info = stat()
            guard lstat(item.path, &info) == 0 else { return nil }
            let modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
            return (item.score, Hit(path: item.path, isFolder: item.isFolder, size: item.isFolder ? 0 : info.st_size, modified: modified))
        }
        .sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.modified > $1.1.modified }
        .prefix(limit).map(\.1)
    }

    private static func stamp(_ path: String) -> Int64? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
    }

    private func scan(_ path: String) -> Folder? {
        // Take the time first: a change during the read then shows up as stale next time.
        guard let stamp = Self.stamp(path), let stream = opendir(path) else { return nil }
        defer { closedir(stream) }
        var folder = Folder(stamp: stamp)
        folder.foldedPath = Self.fold(String(path.dropFirst(root.count)))
        while let entry = readdir(stream) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: UInt8.self, capacity: length) { String(decoding: UnsafeBufferPointer(start: $0, count: length), as: UTF8.self) }
            }
            if name.hasPrefix(".") { continue }
            folder.names.append(name)
            folder.folded += Self.fold(name)
            folder.ends.append(folder.folded.count)
            folder.isFolder.append(entry.pointee.d_type == DT_DIR)
        }
        return folder
    }

    /// Ignores case and accents, so "resume" finds "Résumé".
    static func fold(_ text: String) -> [UInt8] {
        var bytes = Array(text.utf8)
        if bytes.allSatisfy({ $0 < 0x80 }) {
            for i in bytes.indices where (0x41...0x5A).contains(bytes[i]) { bytes[i] += 32 }
            return bytes
        }
        return Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8)
    }

    private static func contains(_ bytes: [UInt8], _ range: Range<Int>, _ word: [UInt8]) -> Bool {
        guard word.count <= range.count else { return false }
        return bytes.withUnsafeBytes { memmem($0.baseAddress! + range.lowerBound, range.count, word, word.count) != nil }
    }

    private static func concurrently<T: Sendable, R: Sendable>(_ items: [T], _ work: @Sendable (T) -> R) -> [R] {
        guard !items.isEmpty else { return [] }
        return [R](unsafeUninitializedCapacity: items.count) { buffer, count in
            nonisolated(unsafe) let base = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: items.count) { (base + $0).initialize(to: work(items[$0])) }
            count = items.count
        }
    }
}
