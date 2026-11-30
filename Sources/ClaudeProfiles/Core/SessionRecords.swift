import Darwin
import Foundation

/// The fields this app reads from a Code session record
/// (claude-code-sessions/<account>/<org>/local_<uuid>.json).
struct SessionRecord: Equatable {
    var sessionID: String?
    var cliSessionID: String?
    var title: String?
    var cwd: String?
    /// Milliseconds since 1970, as Claude writes them.
    var createdAt: Double?
    var lastActivityAt: Double?
    var lastFocusedAt: Double?

    init(_ object: [String: Any]) {
        sessionID = object["sessionId"] as? String
        cliSessionID = object["cliSessionId"] as? String
        title = object["title"] as? String
        cwd = object["cwd"] as? String
        createdAt = (object["createdAt"] as? NSNumber)?.doubleValue
        lastActivityAt = (object["lastActivityAt"] as? NSNumber)?.doubleValue
        lastFocusedAt = (object["lastFocusedAt"] as? NSNumber)?.doubleValue
    }

    /// A record Claude would accept under `name`: its sessionId matches the
    /// file name and it carries createdAt and lastActivityAt.
    func accepted(as name: String) -> Bool {
        guard let sessionID else { return false }
        return "\(sessionID).json" == name && createdAt != nil && lastActivityAt != nil
    }
}

/// Session records parsed once per version of the file. A record runs to
/// 100 KB or more and a profile holds over a thousand, so the sync and the
/// session list parse a file again only after it changed on disk.
final class SessionRecords {
    static let shared = SessionRecords()

    /// What identifies one version of a file: an atomic rename gives a new
    /// inode, a write in place a new size or modification time.
    private struct Stamp: Equatable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
    }

    private var entries: [String: (stamp: Stamp, record: SessionRecord?)] = [:]
    private let lock = NSLock()
    /// How many files were parsed; the tests read it.
    private(set) var parses = 0

    /// The record at `url`; nil when it is missing, is not a regular file
    /// (a symbolic link counts as not one), or does not hold a JSON object.
    func read(_ url: URL) -> SessionRecord? {
        let path = url.path
        guard let stamp = Self.stamp(path) else {
            forget(path)
            return nil
        }
        lock.lock()
        if let entry = entries[path], entry.stamp == stamp {
            lock.unlock()
            return entry.record
        }
        parses += 1
        lock.unlock()
        // The parsed object is thrown away at once; without the pool its
        // autoreleased pieces live until the caller's pool drains.
        let record = autoreleasepool { () -> SessionRecord? in
            guard let data = FileManager.default.contents(atPath: path),
                let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { return nil }
            return SessionRecord(object)
        }
        lock.lock()
        entries[path] = (stamp, record)
        lock.unlock()
        return record
    }

    /// Drops what is remembered for files in `dir` other than `names`, so
    /// removed records do not stay in memory.
    func prune(_ dir: URL, keeping names: Set<String>) {
        let prefix = dir.path.hasSuffix("/") ? dir.path : dir.path + "/"
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { path, _ in
            guard path.hasPrefix(prefix) else { return true }
            return names.contains(String(path.dropFirst(prefix.count)))
        }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    private func forget(_ path: String) {
        lock.lock()
        entries.removeValue(forKey: path)
        lock.unlock()
    }

    private static func stamp(_ path: String) -> Stamp? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Stamp(
            device: info.st_dev, inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
            nanoseconds: info.st_mtimespec.tv_nsec)
    }
}
