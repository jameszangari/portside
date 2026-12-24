import XCTest
@testable import portside

final class AppLauncherTests: XCTestCase {
    private let installed = URL(fileURLWithPath: "/Applications/Steam.app")

    func testRunningAppOpensItsOwnBundle() {
        let own = URL(fileURLWithPath: "/Users/me/Apps/Steam.app")
        let url = AppLauncher.launchURL(bundleURL: own, bundleIdentifier: "com.valvesoftware.steam") { _ in self.installed }
        XCTAssertEqual(url, own)
    }

    /// Steam runs from a plain folder, which Launch Services shows in Finder.
    func testAppRunningFromAFolderOpensTheInstalledApp() {
        let folder = URL(fileURLWithPath: "/Users/me/Library/Application Support/Steam/Steam.AppBundle/Steam")
        let url = AppLauncher.launchURL(bundleURL: folder, bundleIdentifier: "com.valvesoftware.steam") { _ in self.installed }
        XCTAssertEqual(url, installed)
    }

    func testNeverReturnsSomethingThatIsNotAnApp() {
        let folder = URL(fileURLWithPath: "/tmp/tool")
        XCTAssertNil(AppLauncher.launchURL(bundleURL: folder, bundleIdentifier: "x") { _ in folder })
        XCTAssertNil(AppLauncher.launchURL(bundleURL: folder, bundleIdentifier: "x") { _ in nil })
        XCTAssertNil(AppLauncher.launchURL(bundleURL: folder, bundleIdentifier: nil) { _ in self.installed })
    }
}
