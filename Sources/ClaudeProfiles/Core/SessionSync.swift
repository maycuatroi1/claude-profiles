import Darwin
import Foundation

struct SyncReport {
    var added = 0
    var updated = 0
    var participants = 0
    var problems: [String] = []

    var summary: String {
        if participants < 2 { return "Turn on sharing in two or more profiles" }
        if added == 0 && updated == 0 { return "In sync" }
        var parts: [String] = []
        if added > 0 { parts.append("+\(added) new") }
        if updated > 0 { parts.append("\(updated) updated") }
        return parts.joined(separator: ", ")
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
struct SessionSync {
    var dryRun = false
    /// Which records each profile has held, so a removal there sticks.
    var stateFile = Paths.stateFile
    /// Parsed records, kept between runs so an unchanged file is not read again.
    var records = SessionRecords.shared
    private let fm = FileManager.default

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
            let known = Set(state[target.profile.id] ?? [])
            for source in endpoints where source.profile.id != target.profile.id {
                for name in (held[source.profile.id] ?? []).sorted() {
                    let exists = held[target.profile.id]?.contains(name) == true
                    if !exists && known.contains(name) { continue }
                    if exists && targetRunning { continue }
                    let destination = target.dir.appendingPathComponent(name)
                    // Compare the remembered summaries; parse only files that changed.
                    guard let record = records.read(source.dir.appendingPathComponent(name)), record.accepted(as: name)
                    else { continue }
                    if exists {
                        guard let current = records.read(destination), current.accepted(as: name),
                            (record.lastActivityAt ?? 0) > (current.lastActivityAt ?? 0)
                        else { continue }
                    }
                    do {
                        // Read the whole record only to copy it, which is rare.
                        let copied = try autoreleasepool {
                            try copy(source.dir.appendingPathComponent(name), name: name,
                                crossing: source.account != target.account, to: destination)
                        }
                        guard copied else { continue }
                        if exists { report.updated += 1 } else { report.added += 1 }
                        if !dryRun { held[target.profile.id, default: []].insert(name) }
                    } catch {
                        report.problems.append("\(name): \(error.localizedDescription)")
                    }
                }
            }
            // Remember every record this profile has held, so one removed here
            // stays removed; forget names no profile holds any more.
            if !dryRun {
                state[target.profile.id] = known.union(Self.sessionFiles(target.dir)).intersection(everywhere).sorted()
            }
        }
        if !dryRun { saveState(state) }
        for endpoint in endpoints { records.prune(endpoint.dir, keeping: Set(Self.sessionFiles(endpoint.dir))) }
        return report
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

    private func loadState() -> [String: [String]] {
        guard let data = try? Data(contentsOf: stateFile),
            let state = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return [:] }
        return state
    }

    private func saveState(_ state: [String: [String]]) {
        try? makePrivateDirectory(stateFile.deletingLastPathComponent())
        try? JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }
}
