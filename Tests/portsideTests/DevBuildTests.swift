import XCTest
@testable import portside

final class DevBuildTests: XCTestCase {
    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Time formats put a narrow no-break space before AM/PM.
    private func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ") }

    func testStampFromInfoPlist() throws {
        let info: [String: Any] = [
            "PortsideDevBuild": true, "PortsideBuildCommit": "abc1234", "PortsideBuildBranch": "fix/crash",
            "PortsideBuildDirty": true, "PortsideBuildDate": "2026-12-17T20:42:00Z",
        ]
        let dev = try XCTUnwrap(DevBuild.from(info: info, inAppBundle: true, executableDate: nil))
        XCTAssertEqual(dev.commitLabel, "abc1234-dirty")
        let locale = Locale(identifier: "en_US_POSIX")
        let sameDay = Date(timeIntervalSince1970: 1_797_540_000) // 2026-12-17 UTC
        XCTAssertEqual(plain(dev.summary(now: sameDay, calendar: utc, locale: locale)), "fix/crash · abc1234-dirty · built 8:42 PM")
        XCTAssertEqual(plain(dev.summary(now: sameDay.addingTimeInterval(86_400 * 2), calendar: utc, locale: locale)),
                       "fix/crash · abc1234-dirty · built Dec 17 8:42 PM")
    }

    func testReleaseHasNoStampAndSwiftRunIsDev() {
        XCTAssertNil(DevBuild.from(info: ["CFBundleShortVersionString": "2.2.0"], inAppBundle: true, executableDate: nil))
        XCTAssertNil(DevBuild.from(info: nil, inAppBundle: true, executableDate: nil))
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(DevBuild.from(info: nil, inAppBundle: false, executableDate: date), DevBuild(built: date))
        XCTAssertEqual(DevBuild().summary(), "local build")
    }
}
