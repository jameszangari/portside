import XCTest
@testable import portside

final class ProcessExitTests: XCTestCase {
    private func end(_ script: String) throws -> ProcessExit {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.3; \(script)"]
        try process.run()
        return ProcessExit.wait(for: process.processIdentifier)
    }

    func testSaysHowAProcessEnded() throws {
        XCTAssertEqual(try end("exit 3"), .exited(3))
        XCTAssertEqual(try end("kill -KILL $$"), .signaled(SIGKILL))
    }

    func testAProcessThatIsGoneIsUnknown() {
        XCTAssertEqual(ProcessExit.wait(for: 99_999_999), .unknown)
    }

    func testReopensAfterACrashOnly() {
        XCTAssertTrue(NativeDock.shouldReopen(.signaled(SIGSEGV), uptime: 600))
        XCTAssertTrue(NativeDock.shouldReopen(.signaled(SIGTRAP), uptime: 600))
        XCTAssertFalse(NativeDock.shouldReopen(.signaled(SIGKILL), uptime: 600), "Force Quit is on purpose")
        XCTAssertFalse(NativeDock.shouldReopen(.signaled(SIGSEGV), uptime: 5), "may crash at every launch")
        XCTAssertFalse(NativeDock.shouldReopen(.exited(0), uptime: 600))
        XCTAssertFalse(NativeDock.shouldReopen(.unknown, uptime: 600))
    }

    func testTheHelperDoesNotCarryAnAgentsEnvironment() {
        let clean = NativeDock.cleanEnvironment(["HOME": "/h", "CFFIXED_USER_HOME": "/t", "T3CODE_THREAD_ID": "1", "CLAUDE_PID": "2"])
        XCTAssertEqual(clean, ["HOME": "/h", "CFFIXED_USER_HOME": "/t"])
    }
}
