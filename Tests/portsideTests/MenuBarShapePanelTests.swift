import AppKit
import SwiftUI
import XCTest
@testable import portside

@MainActor
final class MenuBarShapePanelTests: XCTestCase {
    /// Outlines from a wide display must not hold the panel open when a
    /// display change makes it smaller: AppKit and Portside then fight over
    /// the size until AppKit throws.
    func testOutlinesNeverSizeThePanel() {
        let model = MenuBarStyleModel()
        model.rects = [CGRect(x: 0, y: 0, width: 400, height: 30)]
        model.visible = true
        let panel = MenuBarStyleOverlay.makePanel(model)
        let narrow = NSRect(x: 0, y: 0, width: 100, height: 20)
        panel.setFrame(narrow, display: false)
        panel.updateConstraintsIfNeeded()
        panel.layoutIfNeeded()
        XCTAssertEqual(panel.contentMinSize, .zero)
        XCTAssertEqual(panel.frame.size, narrow.size)
    }

    private let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    private let side = CGRect(x: 1728, y: 0, width: 1920, height: 1080)

    private func window(_ frame: CGRect, pid: pid_t = 7, owner: String = "Game", layer: Int = 0) -> MenuBarCoverage.Window {
        .init(pid: pid, owner: owner, layer: layer, frame: frame)
    }

    private func bar(on display: CGRect) -> MenuBarCoverage.Window {
        window(CGRect(x: display.minX, y: display.minY, width: display.width, height: 33), pid: 1, owner: "Window Server", layer: 24)
    }

    func testGameThatHidesTheBarCoversOnlyItsDisplay() {
        let covered = MenuBarCoverage.covered(displays: [display, side], windows: [window(display), bar(on: side)], barInFullScreen: false) { $0 == 7 }
        XCTAssertEqual(covered, [0])
    }

    func testBarStillShowingKeepsItsStyling() {
        XCTAssertEqual(MenuBarCoverage.covered(displays: [display], windows: [bar(on: display), window(display)], barInFullScreen: false) { $0 == 7 }, [])
    }

    func testAutoHiddenBarWithNothingOverTheDisplayKeepsItsStyling() {
        let zoomed = window(CGRect(x: 0, y: 33, width: 1728, height: 1084))
        XCTAssertEqual(MenuBarCoverage.covered(displays: [display], windows: [zoomed], barInFullScreen: false) { $0 == 7 }, [])
        // The Dock and capture tools cover displays without being an app.
        XCTAssertEqual(MenuBarCoverage.covered(displays: [display], windows: [window(display, pid: 9, layer: 20)], barInFullScreen: false) { $0 == 7 }, [])
    }

    func testFullScreenSpaceHidesTheStylingUnlessTheBarIsKeptThere() {
        // The bar's window stays listed in a full-screen Space.
        let layer = Int(CGWindowLevelForKey(.desktopWindow)) + 1
        let windows = [bar(on: display), bar(on: side), window(display, pid: 2, owner: "WindowManager", layer: layer)]
        XCTAssertEqual(MenuBarCoverage.covered(displays: [display, side], windows: windows, barInFullScreen: false) { $0 == 7 }, [0])
        XCTAssertEqual(MenuBarCoverage.covered(displays: [display, side], windows: windows, barInFullScreen: true) { $0 == 7 }, [])
    }

    func testStylingStaysOutOfFullScreenSpacesUnlessTheBarIsKeptThere() {
        XCTAssertTrue(MenuBarStyleOverlay.behavior(barInFullScreen: false).contains(.fullScreenNone))
        XCTAssertFalse(MenuBarStyleOverlay.behavior(barInFullScreen: true).contains(.fullScreenNone))
        XCTAssertTrue(MenuBarStyleOverlay.behavior(barInFullScreen: true).contains(.fullScreenAuxiliary))
    }

    /// The Portside Bar's label window is made from this size, so a wrapped
    /// line would be cut off.
    func testWarningLabelIsAsTallAsItsTwoLines() {
        let name = NSHostingView(rootView: MenuBarBarBubble(name: "Malwarebytes Agent", detail: nil))
        let warning = NSHostingView(rootView: MenuBarBarBubble(name: "Malwarebytes Agent", detail: MenuBarBarCaption.advice))
        XCTAssertGreaterThan(warning.fittingSize.height, name.fittingSize.height + 12)
        let size = warning.fittingSize
        warning.frame = NSRect(origin: .zero, size: size)
        warning.layoutSubtreeIfNeeded()
        XCTAssertEqual(warning.fittingSize, size)
    }
}
