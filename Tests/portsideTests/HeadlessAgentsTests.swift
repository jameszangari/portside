import XCTest
@testable import portside

final class HeadlessAgentsTests: XCTestCase {
    func testOnlyOneShotRunsWithoutATerminalCount() {
        let provider = HeadlessAgents.provider
        XCTAssertEqual(provider(["/Users/me/.local/bin/claude", "-p", "--output-format", "stream-json", "hi"], false), "claude")
        XCTAssertEqual(provider(["claude", "--print", "hi"], false), "claude")
        XCTAssertEqual(provider(["/opt/homebrew/bin/codex", "exec", "--json", "hi"], false), "codex")
        XCTAssertEqual(provider(["codex", "--ephemeral", "exec", "hi"], false), "codex")
        XCTAssertNil(provider(["claude", "-p", "hi"], true), "a terminal run is a person's session; hooks cover it")
        XCTAssertNil(provider(["claude"], false), "interactive")
        XCTAssertNil(provider(["claude", "--output-format", "stream-json", "--input-format", "stream-json"], false), "SDK-style session idles between turns")
        XCTAssertNil(provider(["codex", "app-server"], false))
        XCTAssertNil(provider(["node", "claude", "-p"], false))
    }

    func testScratchFoldersAreNotProjects() {
        let home = "/Users/me"
        XCTAssertEqual(HeadlessAgents.project(cwd: "/Users/me/Developer/crate", home: home), "crate")
        XCTAssertNil(HeadlessAgents.project(cwd: "/Users/me/Library/Application Support/Crate/Sessions/7E24AD3B", home: home))
        XCTAssertNil(HeadlessAgents.project(cwd: "/private/var/folders/xy/T/run", home: home))
        XCTAssertNil(HeadlessAgents.project(cwd: "/Users/me", home: home))
        XCTAssertNil(HeadlessAgents.project(cwd: nil, home: home))
    }

    func testARunIsWorkingWhileAliveThenDoneForHalfAnHour() {
        let tracker = HeadlessAgents.Tracker()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let run = HeadlessAgents.Run(pid: 77, provider: "claude", started: start, project: nil,
                                     hostName: "Crate", hostBundleID: "local.jameszangari.Crate")
        let working = tracker.update([run], now: start.addingTimeInterval(5))
        XCTAssertEqual(working.map(\.state), [.running])
        XCTAssertEqual(working.first?.pid, 77)
        XCTAssertEqual(working.first?.host, "Crate")
        XCTAssertEqual(working.first?.focusBundleIDs, ["local.jameszangari.Crate"])

        let ended = start.addingTimeInterval(90)
        let done = tracker.update([], now: ended)
        XCTAssertEqual(done.map(\.state), [.done])
        XCTAssertEqual(done.first?.pid, 0, "a finished run has no process to host the thinking icon")
        XCTAssertEqual(done.first?.updated, ended)
        XCTAssertEqual(done.first?.id, working.first?.id)

        XCTAssertEqual(tracker.update([], now: ended.addingTimeInterval(29 * 60)).count, 1)
        XCTAssertTrue(tracker.update([], now: ended.addingTimeInterval(31 * 60)).isEmpty)
    }

    func testAReusedPidIsANewRun() {
        let tracker = HeadlessAgents.Tracker()
        let first = HeadlessAgents.Run(pid: 5, provider: "codex", started: Date(timeIntervalSince1970: 100), project: nil, hostName: "Crate", hostBundleID: nil)
        let second = HeadlessAgents.Run(pid: 5, provider: "codex", started: Date(timeIntervalSince1970: 500), project: nil, hostName: "Crate", hostBundleID: nil)
        _ = tracker.update([first], now: Date(timeIntervalSince1970: 200))
        let sessions = tracker.update([second], now: Date(timeIntervalSince1970: 600))
        XCTAssertEqual(Set(sessions.map(\.state)), [.running, .done])
        XCTAssertEqual(Set(sessions.map(\.id)).count, 2)
    }
}
