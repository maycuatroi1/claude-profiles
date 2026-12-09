import XCTest

@testable import ClaudeProfiles

final class SessionSyncTests: XCTestCase {
    var sandbox: Sandbox!
    var personal: Profile!
    var work: Profile!
    var personalDir: URL!
    var workDir: URL!
    var records: SessionRecords!

    override func setUpWithError() throws {
        sandbox = try Sandbox()
        personal = try sandbox.profile("personal", account: accountA, orgs: [orgA: "2026-10-05T07:00:00Z"])
        work = try sandbox.profile(
            "work", account: accountB, orgs: [orgB: "2026-10-05T07:00:00Z", oldOrg: "2025-01-01T00:00:00Z"])
        personalDir = sandbox.sessionsDir("personal", account: accountA, org: orgA)
        workDir = sandbox.sessionsDir("work", account: accountB, org: orgB)
        records = SessionRecords()
    }

    private func sync(running: Set<String> = [], dryRun: Bool = false, profiles: [Profile]? = nil) -> SyncReport {
        SessionSync(dryRun: dryRun, stateFile: sandbox.stateFile, records: records)
            .run(profiles ?? [personal, work], running: running)
    }

    func testCopiesSessionsIntoTheOtherAccount() throws {
        let one = try sandbox.session(1, in: personalDir, activity: 100, extra: ["bridgeSessionIds": ["b"], "title": "one"])
        let two = try sandbox.session(2, in: personalDir, activity: 200)
        try Data(#"{"sessionId": "local_broken"}"#.utf8).write(to: personalDir.appendingPathComponent("local_broken.json"))

        let report = sync()

        XCTAssertEqual(report.added, 2)
        XCTAssertEqual(report.participants, 2)
        XCTAssertEqual(sandbox.files(in: workDir), [one, two])
        let copied = try sandbox.record(one, in: workDir)
        XCTAssertEqual(copied["title"] as? String, "one")
        XCTAssertNil(copied["bridgeSessionIds"], "Remote Control links belong to the other account")

        let attributes = try FileManager.default.attributesOfItem(atPath: workDir.appendingPathComponent(one).path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular)
    }

    func testSessionsFlowBothWays() throws {
        let mine = try sandbox.session(1, in: personalDir, activity: 100)
        let theirs = try sandbox.session(2, in: workDir, activity: 100)

        XCTAssertEqual(sync().added, 2)
        XCTAssertEqual(sandbox.files(in: personalDir), [mine, theirs])
        XCTAssertEqual(sandbox.files(in: workDir), [mine, theirs])
    }

    func testDryRunChangesNothing() throws {
        try sandbox.session(1, in: personalDir, activity: 100)

        XCTAssertEqual(sync(dryRun: true).added, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workDir.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.stateFile.path))
    }

    func testRemovedSessionStaysRemoved() throws {
        let one = try sandbox.session(1, in: personalDir, activity: 100)
        _ = sync()
        try FileManager.default.removeItem(at: workDir.appendingPathComponent(one))

        for _ in 0..<3 { _ = sync() }

        XCTAssertEqual(sandbox.files(in: workDir), [])
        XCTAssertEqual(sandbox.files(in: personalDir), [one])
    }

    func testNewerRecordReplacesOlderInAClosedProfile() throws {
        let two = try sandbox.session(2, in: personalDir, activity: 200, extra: ["title": "old"])
        _ = sync()
        try sandbox.session(2, in: workDir, activity: 900, extra: ["title": "continued in work"])

        XCTAssertEqual(sync().updated, 1)
        XCTAssertEqual(try sandbox.record(two, in: personalDir)["title"] as? String, "continued in work")
        let again = sync()
        XCTAssertEqual(again.added + again.updated, 0)
    }

    func testRunningProfileOnlyReceivesNewSessions() throws {
        let two = try sandbox.session(2, in: personalDir, activity: 200, extra: ["title": "old"])
        _ = sync()
        try sandbox.session(2, in: workDir, activity: 900, extra: ["title": "continued in work"])
        let three = try sandbox.session(3, in: workDir, activity: 300)

        let report = sync(running: [personal.id])

        XCTAssertEqual(report.updated, 0, "a running Claude would write its in-memory copy back")
        XCTAssertEqual(report.added, 1)
        XCTAssertEqual(try sandbox.record(two, in: personalDir)["title"] as? String, "old")
        XCTAssertTrue(sandbox.files(in: personalDir).contains(three))
    }

    func testSameAccountKeepsRemoteControlLinks() throws {
        let twin = try sandbox.profile("twin", account: accountA, orgs: [orgA: "2026-10-05T07:00:00Z"])
        let one = try sandbox.session(1, in: personalDir, activity: 100, extra: ["bridgeSessionIds": ["b"]])

        _ = sync(profiles: [personal, twin])

        let twinDir = sandbox.sessionsDir("twin", account: accountA, org: orgA)
        XCTAssertEqual(try sandbox.record(one, in: twinDir)["bridgeSessionIds"] as? [String], ["b"])
    }

    func testProfileWithoutSharingIsLeftAlone() throws {
        work.shareSessions = false
        try sandbox.session(1, in: personalDir, activity: 100)

        let report = sync()

        XCTAssertEqual(report.participants, 1)
        XCTAssertEqual(report.added, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workDir.path))
    }

    func testSignedOutProfileIsSkipped() throws {
        let fresh = try sandbox.profile("fresh", account: nil)
        try sandbox.session(1, in: personalDir, activity: 100)

        XCTAssertEqual(sync(profiles: [personal, fresh]).participants, 1)
    }

    func testUnchangedRecordsAreNotParsedAgain() throws {
        let one = try sandbox.session(1, in: personalDir, activity: 100)
        try sandbox.session(2, in: workDir, activity: 100)
        // The first run reads the originals, the second the copies it wrote.
        _ = sync()
        _ = sync()
        let parsed = records.parses

        for _ in 0..<3 { XCTAssertEqual(sync().added + sync().updated, 0) }
        XCTAssertEqual(records.parses, parsed, "nothing changed, so nothing is read again")

        try sandbox.session(1, in: personalDir, activity: 500, extra: ["title": "newer"])
        XCTAssertEqual(sync().updated, 1)
        XCTAssertEqual(try sandbox.record(one, in: workDir)["title"] as? String, "newer")
        XCTAssertEqual(records.parses, parsed + 1, "only the changed record; its copy is read on the next run")
    }

    private let day: Double = 86_400_000
    private var today: Date { Date(timeIntervalSince1970: 400 * 86_400) }
    private var todayMs: Double { today.timeIntervalSince1970 * 1000 }

    private func windowed(
        running: Set<String> = [], dryRun: Bool = false, profiles: [Profile]? = nil, now: Date? = nil
    ) -> SyncReport {
        SessionSync(
            dryRun: dryRun, keepDays: 14, stateFile: sandbox.stateFile, records: records,
            agedDir: sandbox.root.appendingPathComponent("Aged"), now: now ?? today
        ).run(profiles ?? [personal, work], running: running)
    }

    private func agedFiles(_ profile: String) -> [String] {
        SessionSync.sessionFiles(sandbox.root.appendingPathComponent("Aged/\(profile)"))
    }

    func testQuietSessionsAreNotCopied() throws {
        let fresh = try sandbox.session(1, in: personalDir, activity: todayMs - 2 * day)
        try sandbox.session(2, in: personalDir, activity: todayMs - 30 * day)

        let report = windowed()

        XCTAssertEqual(report.added, 1)
        XCTAssertEqual(sandbox.files(in: workDir), [fresh])
    }

    func testQuietCopyIsSetAsideWhereAnotherProfileKeepsIt() throws {
        let old = try sandbox.session(1, in: personalDir, activity: todayMs - 30 * day)
        _ = sync()
        XCTAssertEqual(sandbox.files(in: workDir), [old])

        let report = windowed()

        XCTAssertEqual(report.aged, 1)
        XCTAssertEqual(sandbox.files(in: personalDir), [old], "the first profile in the list keeps a tie")
        XCTAssertEqual(sandbox.files(in: workDir), [])
        XCTAssertEqual(agedFiles("work"), [old])
        XCTAssertEqual(windowed().aged + windowed().added, 0)
    }

    func testTheKeptCopyHasTheNewestContent() throws {
        let old = try sandbox.session(1, in: personalDir, activity: todayMs - 40 * day, extra: ["title": "first"])
        _ = sync()
        try sandbox.session(1, in: workDir, activity: todayMs - 20 * day, extra: ["title": "continued"])

        XCTAssertEqual(windowed(running: [personal.id]).aged, 0, "the newer copy is the keeper while the older one runs")
        let report = windowed()

        XCTAssertEqual(report.aged, 1)
        let holders = [personalDir!, workDir!].filter { sandbox.files(in: $0) == [old] }
        XCTAssertEqual(holders.count, 1)
        XCTAssertEqual(try sandbox.record(old, in: holders[0])["title"] as? String, "continued")
    }

    func testTheOnlyCopyIsNeverSetAside() throws {
        let old = try sandbox.session(1, in: workDir, activity: todayMs - 90 * day)

        XCTAssertEqual(windowed().aged, 0)
        XCTAssertEqual(sandbox.files(in: workDir), [old])
    }

    func testRunningProfileKeepsItsCopies() throws {
        let old = try sandbox.session(1, in: personalDir, activity: todayMs - 30 * day)
        _ = sync()

        XCTAssertEqual(windowed(running: [work.id]).aged, 0)
        XCTAssertEqual(sandbox.files(in: workDir), [old])
    }

    func testSetAsideCopyComesBackWhenTheSessionIsActiveAgain() throws {
        let old = try sandbox.session(1, in: personalDir, activity: todayMs - 30 * day)
        _ = sync()
        _ = windowed()
        XCTAssertEqual(sandbox.files(in: workDir), [])

        try sandbox.session(1, in: personalDir, activity: todayMs - day, extra: ["title": "picked up again"])
        let report = windowed()

        XCTAssertEqual(report.added, 1)
        XCTAssertEqual(try sandbox.record(old, in: workDir)["title"] as? String, "picked up again")
    }

    func testRemovedByHandStaysRemovedUnderAWindow() throws {
        let fresh = try sandbox.session(1, in: personalDir, activity: todayMs - day)
        _ = windowed()
        try FileManager.default.removeItem(at: workDir.appendingPathComponent(fresh))

        XCTAssertEqual(windowed().added, 0)
        XCTAssertEqual(sandbox.files(in: workDir), [])
    }

    func testSetAsideCopiesArePurgedAfterAWeek() throws {
        let old = try sandbox.session(1, in: personalDir, activity: todayMs - 30 * day)
        _ = sync()
        _ = windowed()
        XCTAssertEqual(agedFiles("work"), [old])

        _ = windowed(now: today.addingTimeInterval(8 * 86_400))

        XCTAssertEqual(agedFiles("work"), [])
    }

    func testDryRunCountsButMovesNothing() throws {
        let old = try sandbox.session(1, in: personalDir, activity: todayMs - 30 * day)
        _ = sync()

        XCTAssertEqual(windowed(dryRun: true).aged, 1)
        XCTAssertEqual(sandbox.files(in: workDir), [old])
    }

    func testReadsTheStateFileOfEarlierVersions() throws {
        let one = try sandbox.session(1, in: personalDir, activity: 100)
        try JSONEncoder().encode(["work": [one]]).write(to: sandbox.stateFile)

        XCTAssertEqual(sync().added, 0, "work held it before and removed it")
        let state = try JSONDecoder().decode(SyncState.self, from: Data(contentsOf: sandbox.stateFile))
        XCTAssertEqual(state.held["work"], [one])
    }

    func testRemovedRecordsAreForgotten() throws {
        let one = try sandbox.session(1, in: personalDir, activity: 100)
        _ = sync()
        _ = sync()
        XCTAssertEqual(records.count, 2)

        try FileManager.default.removeItem(at: personalDir.appendingPathComponent(one))
        try FileManager.default.removeItem(at: workDir.appendingPathComponent(one))
        _ = sync()

        XCTAssertEqual(records.count, 0)
    }
}
