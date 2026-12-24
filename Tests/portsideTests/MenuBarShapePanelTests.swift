import AppKit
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
}
