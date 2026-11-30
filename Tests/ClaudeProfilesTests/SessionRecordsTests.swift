import XCTest

@testable import ClaudeProfiles

final class SessionRecordsTests: XCTestCase {
    func testParsesOncePerVersionOfTheFile() throws {
        let sandbox = try Sandbox()
        let dir = sandbox.root.appendingPathComponent("sessions", isDirectory: true)
        let name = try sandbox.session(1, in: dir, activity: 100, extra: ["title": "first", "cliSessionId": "c"])
        let url = dir.appendingPathComponent(name)
        let records = SessionRecords()

        let record = try XCTUnwrap(records.read(url))
        XCTAssertEqual(record.title, "first")
        XCTAssertEqual(record.cliSessionID, "c")
        XCTAssertEqual(record.lastActivityAt, 100)
        XCTAssertTrue(record.accepted(as: name))
        XCTAssertFalse(record.accepted(as: "local_other.json"))
        _ = records.read(url)
        XCTAssertEqual(records.parses, 1)

        // Rewritten in place, as Claude does when a session moves on.
        try sandbox.session(1, in: dir, activity: 200, extra: ["title": "second"])
        XCTAssertEqual(records.read(url)?.title, "second")
        XCTAssertEqual(records.parses, 2)
    }

    func testSymbolicLinksAndMissingFilesAreNotRecords() throws {
        let sandbox = try Sandbox()
        let dir = sandbox.root.appendingPathComponent("sessions", isDirectory: true)
        let name = try sandbox.session(1, in: dir, activity: 100)
        let link = dir.appendingPathComponent("local_link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir.appendingPathComponent(name))
        let records = SessionRecords()

        XCTAssertNil(records.read(link))
        XCTAssertNil(records.read(dir.appendingPathComponent("local_gone.json")))
        XCTAssertNotNil(records.read(dir.appendingPathComponent(name)))

        records.prune(dir, keeping: [])
        XCTAssertEqual(records.count, 0)
    }
}
