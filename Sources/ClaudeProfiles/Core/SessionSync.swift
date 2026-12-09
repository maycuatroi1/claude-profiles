import Darwin
import Foundation

struct SyncReport {
    var added = 0
    var updated = 0
    var aged = 0
    var participants = 0
    var problems: [String] = []

    var summary: String {
        if participants < 2 { return "Turn on sharing in two or more profiles" }
        if added == 0 && updated == 0 && aged == 0 { return "In sync" }
        var parts: [String] = []
        if added > 0 { parts.append("+\(added) new") }
        if updated > 0 { parts.append("\(updated) updated") }
        if aged > 0 { parts.append("\(aged) older copies set aside") }
        return parts.joined(separator: ", ")
    }
}

struct SyncState: Codable, Equatable {
    var held: [String: [String]] = [:]
    var aged: [String: [String]] = [:]

    init(held: [String: [String]] = [:], aged: [String: [String]] = [:]) {
        self.held = held
        self.aged = aged
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let legacy = try? container.decode([String: [String]].self) {
            self.init(held: legacy)
        } else {
            let keyed = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                held: try keyed.decodeIfPresent([String: [String]].self, forKey: .held) ?? [:],
                aged: try keyed.decodeIfPresent([String: [String]].self, forKey: .aged) ?? [:])
        }
    }
}

/// Copies Code session records between the profiles that share them.
///
/// - A record missing from a profile is added, unless that profile had it at
///   the last sync and the user removed it there since.
/// - A record present on both sides is replaced by the copy with the newer
///   `lastActivityAt`, but only while the receiving profile is closed: a
///   running Claude keeps its sessions in memory and would write over it.
/// - `bridgeSessionIds` (Remote Control links) belong to one account and are
///   dropped when a record crosses to a different account.
/// - With `keepDays`, a session quiet for longer is not copied, and a closed
///   profile sets its copy aside when another profile keeps the record, so
///   each Claude loads fewer records. It comes back once the session is
///   active again.
struct SessionSync {
    var dryRun = false
    /// Which records each profile has held, so a removal there sticks.
    var stateFile = Paths.stateFile
    /// Parsed records, kept between runs so an unchanged file is not read again.
    var records = SessionRecords.shared
    var keepDays: Int?
    var agedDir = Paths.agedDir
    var now = Date()
    private let fm = FileManager.default

    static let agedRetention: TimeInterval = 7 * 86400

    init(
        dryRun: Bool = false, keepDays: Int? = nil, stateFile: URL = Paths.stateFile,
        records: SessionRecords = .shared, agedDir: URL = Paths.agedDir, now: Date = Date()
    ) {
        self.dryRun = dryRun
        self.keepDays = keepDays.flatMap { $0 > 0 ? $0 : nil }
        self.stateFile = stateFile
        self.records = records
        self.agedDir = agedDir
        self.now = now
    }

    struct Endpoint {
        let profile: Profile
        let account: String
        let dir: URL
    }

    static func sessionDir(_ profile: Profile) -> URL? {
        let info = AccountInfo.read(profile.dataURL)
        guard let account = info.accountUUID, let org = info.orgUUID else { return nil }
        return profile.dataURL.appendingPathComponent(sessionsFolder)
            .appendingPathComponent(account).appendingPathComponent(org)
    }

    static func sessionFiles(_ dir: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix("local_") && $0.hasSuffix(".json") }.sorted()
    }

    func run(_ profiles: [Profile], running: Set<String>) -> SyncReport {
        var report = SyncReport()
        let endpoints = profiles.filter(\.shareSessions).compactMap(endpoint)
        report.participants = endpoints.count
        guard endpoints.count > 1 else { return report }

        var state = loadState()
        var held = Dictionary(uniqueKeysWithValues: endpoints.map { ($0.profile.id, Set(Self.sessionFiles($0.dir))) })
        let everywhere = held.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        for target in endpoints {
            if !dryRun {
                do { try makePrivateDirectory(target.dir) } catch {
                    report.problems.append("\(target.profile.name): \(error.localizedDescription)")
                    continue
                }
            }
            let targetRunning = running.contains(target.profile.id)
            let known = Set(state.held[target.profile.id] ?? [])
            var aged = Set(state.aged[target.profile.id] ?? [])
            for source in endpoints where source.profile.id != target.profile.id {
                for name in (held[source.profile.id] ?? []).sorted() {
                    let exists = held[target.profile.id]?.contains(name) == true
                    if !exists && known.contains(name) && !aged.contains(name) { continue }
                    if exists && targetRunning { continue }
                    let destination = target.dir.appendingPathComponent(name)
                    // Compare the remembered summaries; parse only files that changed.
                    guard let record = records.read(source.dir.appendingPathComponent(name)), record.accepted(as: name)
                    else { continue }
                    if exists {
                        guard let current = records.read(destination), current.accepted(as: name),
                            (record.lastActivityAt ?? 0) > (current.lastActivityAt ?? 0)
                        else { continue }
                    } else if !isRecent(record) {
                        continue
                    }
                    do {
                        // Read the whole record only to copy it, which is rare.
                        let copied = try autoreleasepool {
                            try copy(source.dir.appendingPathComponent(name), name: name,
                                crossing: source.account != target.account, to: destination)
                        }
                        guard copied else { continue }
                        if exists { report.updated += 1 } else { report.added += 1 }
                        if !dryRun {
                            held[target.profile.id, default: []].insert(name)
                            aged.remove(name)
                        }
                    } catch {
                        report.problems.append("\(name): \(error.localizedDescription)")
                    }
                }
            }
            if keepDays != nil && !targetRunning {
                for name in (held[target.profile.id] ?? []).sorted() {
                    guard let record = records.read(target.dir.appendingPathComponent(name)), record.accepted(as: name),
                        !isRecent(record),
                        let keeper = keeper(of: name, endpoints: endpoints, held: held), keeper != target.profile.id
                    else { continue }
                    do {
                        try setAside(target.dir.appendingPathComponent(name), profile: target.profile.id)
                        report.aged += 1
                        if !dryRun {
                            held[target.profile.id]?.remove(name)
                            aged.insert(name)
                        }
                    } catch {
                        report.problems.append("\(name): \(error.localizedDescription)")
                    }
                }
            }
            // Remember every record this profile has held, so one removed here
            // stays removed; forget names no profile holds any more.
            if !dryRun {
                state.held[target.profile.id] = known.union(Self.sessionFiles(target.dir)).intersection(everywhere).sorted()
                state.aged[target.profile.id] = aged.intersection(everywhere).sorted()
            }
        }
        if !dryRun {
            saveState(state)
            purgeAged()
        }
        for endpoint in endpoints { records.prune(endpoint.dir, keeping: Set(Self.sessionFiles(endpoint.dir))) }
        return report
    }

    private func isRecent(_ record: SessionRecord) -> Bool {
        guard let keepDays else { return true }
        let cutoff = (now.timeIntervalSince1970 - Double(keepDays) * 86400) * 1000
        return (record.lastActivityAt ?? 0) >= cutoff
    }

    private func keeper(of name: String, endpoints: [Endpoint], held: [String: Set<String>]) -> String? {
        let holders = endpoints.enumerated().filter { held[$0.element.profile.id]?.contains(name) == true }
        guard holders.count > 1 else { return nil }
        let ranked = holders.map { index, endpoint in
            (id: endpoint.profile.id, index: index,
             activity: records.read(endpoint.dir.appendingPathComponent(name))?.lastActivityAt ?? 0)
        }
        return ranked.min { $0.activity != $1.activity ? $0.activity > $1.activity : $0.index < $1.index }?.id
    }

    private func setAside(_ file: URL, profile: String) throws {
        guard !dryRun else { return }
        let folder = agedDir.appendingPathComponent(profile, isDirectory: true)
        try makePrivateDirectory(folder)
        let destination = folder.appendingPathComponent(file.lastPathComponent)
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: file, to: destination)
        // A rename keeps the old modification date; the purge counts from the move.
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: destination.path)
    }

    private func purgeAged() {
        guard let folders = try? fm.contentsOfDirectory(at: agedDir, includingPropertiesForKeys: nil) else { return }
        for folder in folders {
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files {
                let moved = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let moved, now.timeIntervalSince(moved) > Self.agedRetention { try? fm.removeItem(at: file) }
            }
        }
    }

    private func endpoint(_ profile: Profile) -> Endpoint? {
        let info = AccountInfo.read(profile.dataURL)
        guard let account = info.accountUUID, let dir = Self.sessionDir(profile) else { return nil }
        return Endpoint(profile: profile, account: account, dir: dir)
    }

    /// Copies the record at `source` to `destination` if it still is one
    /// Claude would accept; false when it no longer is.
    private func copy(_ source: URL, name: String, crossing: Bool, to destination: URL) throws -> Bool {
        guard let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            var data = try? Data(contentsOf: source),
            var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            SessionRecord(object).accepted(as: name)
        else { return false }
        guard !dryRun else { return true }
        if crossing, object["bridgeSessionIds"] != nil {
            object.removeValue(forKey: "bridgeSessionIds")
            data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        }
        // Write beside the target under a dot name Claude ignores, then rename
        // over it so Claude never reads half a file.
        let temp = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(getpid()).tmp")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if rename(temp.path, destination.path) != 0 {
            let code = errno
            try? fm.removeItem(at: temp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return true
    }

    private func loadState() -> SyncState {
        guard let data = try? Data(contentsOf: stateFile),
            let state = try? JSONDecoder().decode(SyncState.self, from: data)
        else { return SyncState() }
        return state
    }

    private func saveState(_ state: SyncState) {
        try? makePrivateDirectory(stateFile.deletingLastPathComponent())
        try? JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }
}
