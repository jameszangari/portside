import XCTest
@testable import portside

final class ActivityIconSettingsTests: XCTestCase {
    func testAudioWorkstationsAreAlwaysMeasured() throws {
        let fresh = ActivityIconSettings()
        XCTAssertFalse(fresh.measureAudioPlayback, "measuring every app stays opt-in")
        XCTAssertTrue(fresh.measuredApps.contains("com.ableton.live"))
        let old = try JSONDecoder().decode(ActivityIconSettings.self, from: Data(#"{"audio":true}"#.utf8))
        XCTAssertEqual(old.measuredApps, ActivityIconSettings.defaultMeasuredApps, "a file from before the list gets the defaults")
        var custom = ActivityIconSettings()
        custom.measuredApps = ["com.example.daw"]
        let restored = try JSONDecoder().decode(ActivityIconSettings.self, from: JSONEncoder().encode(custom))
        XCTAssertEqual(restored.measuredApps, ["com.example.daw"])
    }

    func testSpliceJoinsAnUncustomizedSavedList() throws {
        XCTAssertTrue(ActivityIconSettings().measuredApps.contains("com.splice.Splice"))
        let list = try JSONEncoder().encode(ActivityIconSettings.previousMeasuredApps)
        let json = #"{"measuredApps":"# + String(decoding: list, as: UTF8.self) + "}"
        let upgraded = try JSONDecoder().decode(ActivityIconSettings.self, from: Data(json.utf8))
        XCTAssertEqual(upgraded.measuredApps, ActivityIconSettings.defaultMeasuredApps, "the old default list gains Splice")
        let trimmed = try JSONDecoder().decode(ActivityIconSettings.self, from: Data(#"{"measuredApps":["com.ableton.live"]}"#.utf8))
        XCTAssertEqual(trimmed.measuredApps, ["com.ableton.live"], "a customized list is left alone")
    }
}
