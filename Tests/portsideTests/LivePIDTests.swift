import AppKit
import XCTest
@testable import portside

final class LivePIDTests: XCTestCase {
    private let path = "/nonexistent/Chat.app/Contents/MacOS/Chat"

    func testFindsTheProcessByItsExecutable() {
        let table: [pid_t: String] = [10: path, 11: "/nonexistent/Chat.app/Contents/Frameworks/Helper", 0: path]
        let live = LivePID(processes: { Array(table.keys) }, executable: { table[$0] })
        XCTAssertEqual(live.resolve(path: path, launched: nil, terminated: false), 10)
    }

    func testTwoCopiesAreNotGuessed() {
        let live = LivePID(processes: { [10, 11] }, executable: { _ in self.path })
        XCTAssertNil(live.resolve(path: path, launched: nil, terminated: false))
    }

    func testSearchesOnceWhileTheProcessLives() {
        var searches = 0
        let live = LivePID(processes: { searches += 1; return [10] }, executable: { _ in self.path })
        for _ in 0..<3 { XCTAssertEqual(live.resolve(path: path, launched: nil, terminated: false), 10) }
        XCTAssertEqual(searches, 1)
    }

    func testAQuitAppKeepsItsIDAndIsNotSearched() {
        var searches = 0
        let live = LivePID(processes: { searches += 1; return [10] }, executable: { _ in self.path })
        XCTAssertNil(live.resolve(path: path, launched: nil, terminated: true))
        XCTAssertEqual(searches, 0)
        _ = live.resolve(path: path, launched: nil, terminated: false)
        XCTAssertEqual(live.resolve(path: path, launched: nil, terminated: true), 10)
    }

    func testAFailedSearchWaitsBeforeTheNext() {
        var searches = 0
        var time = 100.0
        let live = LivePID(processes: { searches += 1; return [] }, executable: { _ in nil }, now: { time })
        for _ in 0..<3 { XCTAssertNil(live.resolve(path: path, launched: nil, terminated: false)) }
        XCTAssertEqual(searches, 1)
        time += 6
        _ = live.resolve(path: path, launched: nil, terminated: false)
        XCTAssertEqual(searches, 2)
    }

    func testReadsThisProcessFromTheSystem() {
        let me = getpid()
        XCTAssertTrue(LivePID.allProcesses().contains(me))
        XCTAssertNotNil(LivePID.executablePath(me))
        XCTAssertEqual(NSRunningApplication.current.livePID, me)
    }
}
