import CoreGraphics
import XCTest

@testable import ClaudeProfiles

final class WindowLayoutTests: XCTestCase {
    let laptop = CGRect(x: 0, y: 25, width: 1512, height: 920)
    let external = CGRect(x: 1512, y: -200, width: 2560, height: 1415)

    func testOneWindowFillsTheDisplay() {
        XCTAssertEqual(WindowLayout.slots(count: 1, screens: [laptop]), [CGRect(x: 8, y: 33, width: 1496, height: 904)])
    }

    func testThreeWindowsShareOneDisplayInColumns() {
        let slots = WindowLayout.slots(count: 3, screens: [laptop])

        XCTAssertEqual(slots.count, 3)
        XCTAssertEqual(Set(slots.map(\.minY)), [33])
        XCTAssertEqual(Set(slots.map(\.width)).count, 1)
        XCTAssertLessThan(slots[0].maxX, slots[1].minX)
        XCTAssertLessThanOrEqual(slots[2].maxX, laptop.maxX - 7)
    }

    func testFiveWindowsUseTwoRows() {
        let slots = WindowLayout.slots(count: 5, screens: [laptop])

        XCTAssertEqual(Set(slots.map(\.minY)).count, 2)
        XCTAssertEqual(slots.filter { $0.minY == slots[0].minY }.count, 3)
        XCTAssertTrue(slots.allSatisfy { laptop.contains($0) })
    }

    func testDisplaysAreUsedLeftToRightBeforeSplitting() {
        let two = WindowLayout.slots(count: 2, screens: [external, laptop])
        XCTAssertTrue(laptop.contains(two[0]))
        XCTAssertTrue(external.contains(two[1]))

        let three = WindowLayout.slots(count: 3, screens: [laptop, external])
        XCTAssertEqual(three.filter { laptop.contains($0) }.count, 2)
        XCTAssertEqual(three.filter { external.contains($0) }.count, 1)
    }

    func testTopMarginLeavesRoomForTags() {
        let slot = WindowLayout.slots(count: 1, screens: [laptop], topMargin: 24)[0]

        XCTAssertEqual(slot.minY, 57)
        XCTAssertEqual(slot.maxY, 937)
    }

    func testFlippedRoundTrips() {
        let rect = CGRect(x: 10, y: 20, width: 300, height: 200)
        XCTAssertEqual(WindowLayout.flipped(rect, mainHeight: 982), CGRect(x: 10, y: 762, width: 300, height: 200))
        XCTAssertEqual(WindowLayout.flipped(WindowLayout.flipped(rect, mainHeight: 982), mainHeight: 982), rect)
    }

    func testTagSitsAboveTheWindowWhenThereIsRoom() {
        let window = CGRect(x: 100, y: 200, width: 800, height: 600)
        let tag = WindowLayout.tagFrame(size: CGSize(width: 90, height: 20), window: window, screens: [laptop])

        XCTAssertEqual(tag, CGRect(x: 455, y: 178, width: 90, height: 20))
    }

    func testTagGoesInsideAWindowAgainstTheMenuBar() {
        let window = CGRect(x: 0, y: 25, width: 1512, height: 900)
        let tag = WindowLayout.tagFrame(size: CGSize(width: 90, height: 20), window: window, screens: [laptop])

        XCTAssertEqual(tag.minY, 31)
    }
}

final class ClaudeWindowsTests: XCTestCase {
    private func info(_ id: Int, pid: Int, _ rect: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
        [
            kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
            kCGWindowAlpha as String: alpha,
            kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary,
        ]
    }

    func testKeepsOrdinaryWindowsFrontToBack() {
        let windows = ClaudeWindows.parse([
            info(1, pid: 10, CGRect(x: 0, y: 0, width: 30, height: 20)),
            info(2, pid: 10, CGRect(x: 0, y: 0, width: 900, height: 700)),
            info(3, pid: 11, CGRect(x: 0, y: 0, width: 900, height: 700), layer: 25),
            info(4, pid: 12, CGRect(x: 0, y: 0, width: 900, height: 700), alpha: 0),
            info(5, pid: 13, CGRect(x: 50, y: 60, width: 800, height: 600)),
        ])

        XCTAssertEqual(windows.map(\.id), [2, 5])
        XCTAssertEqual(windows.map(\.depth), [1, 4])
        XCTAssertEqual(windows[1].frame, CGRect(x: 50, y: 60, width: 800, height: 600))
    }
}

final class SessionStatusTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_000_000)

    func testAskingNeedsYou() {
        XCTAssertEqual(SessionStatus(state: .asking, changed: now, lastFocused: now.addingTimeInterval(60)), .needsYou)
    }

    func testFinishedTurnIsDoneUntilShownAgain() {
        XCTAssertEqual(SessionStatus(state: .idle, changed: now, lastFocused: now.addingTimeInterval(-60)), .done)
        XCTAssertEqual(SessionStatus(state: .idle, changed: now, lastFocused: nil), .done)
        XCTAssertEqual(SessionStatus(state: .idle, changed: now, lastFocused: now.addingTimeInterval(5)), .idle)
        XCTAssertEqual(SessionStatus(state: .working, changed: now, lastFocused: nil), .working)
    }

    func testRowsPutWhatWaitsFirstAndFilter() {
        let work = Profile(id: "work", name: "Công ty", dataDir: "/w", color: 1, shareSessions: true)
        let home = Profile(id: "home", name: "Home", dataDir: nil, color: 0, shareSessions: true)
        func session(_ id: String, _ profile: Profile, title: String, minutes: Double) -> RunningSession {
            RunningSession(
                id: id, profileID: profile.id, pid: 1, title: title, cwd: "/repo/\(title)",
                lastActivity: now.addingTimeInterval(-minutes * 60))
        }
        let sessions = [
            "home": [session("a", home, title: "release", minutes: 1), session("b", home, title: "docs", minutes: 30)],
            "work": [session("c", work, title: "billing", minutes: 5), session("d", work, title: "infra", minutes: 2)],
        ]
        let statuses: [String: SessionStatus] = [
            "home/a": .working, "home/b": .done, "work/c": .needsYou, "work/d": .idle,
        ]

        let rows = WaitingRow.rows(profiles: [home, work], sessions: sessions, statuses: statuses, query: "")
        XCTAssertEqual(rows.map(\.id), ["work/c", "home/b", "home/a", "work/d"])

        let found = WaitingRow.rows(profiles: [home, work], sessions: sessions, statuses: statuses, query: "cong")
        XCTAssertEqual(found.map(\.id), ["work/c", "work/d"], "matches the profile name without diacritics")
    }
}
