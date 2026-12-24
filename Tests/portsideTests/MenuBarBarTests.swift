import AppKit
import XCTest
@testable import portside

/// The Portside Bar's grid, keyboard and order, and the layout editor's grid.
final class MenuBarBarTests: XCTestCase {
    func testBarGridWrapsAndFindsTheSlotUnderADraggedIcon() {
        let grid = MenuBarBarGrid(count: 7, perLine: 4, iconSize: 22)
        XCTAssertEqual(grid.lines, 2)
        XCTAssertEqual(grid.columns, 4)
        for index in 0..<7 { XCTAssertEqual(grid.index(at: grid.origin(index)), index) }
        XCTAssertEqual(grid.index(at: CGPoint(x: -500, y: -500)), 0)
        XCTAssertEqual(grid.index(at: CGPoint(x: 900, y: 900)), 6, "past the end is the last slot")
        XCTAssertEqual(grid.index(at: CGPoint(x: grid.step * 0.4, y: 0)), 0)
        XCTAssertEqual(grid.index(at: CGPoint(x: grid.step * 0.6, y: 0)), 1)
        XCTAssertGreaterThan(MenuBarBarGrid.perLine(width: 1512, iconSize: 22), 40)
    }

    func testKeyboardMovesAndJumpsToAName() {
        XCTAssertEqual(MenuBarBarKeys.move(124, from: nil, count: 5, columns: 5), 0)
        XCTAssertEqual(MenuBarBarKeys.move(124, from: 4, count: 5, columns: 5), 0)
        XCTAssertEqual(MenuBarBarKeys.move(123, from: 0, count: 5, columns: 5), 4)
        XCTAssertEqual(MenuBarBarKeys.move(125, from: 1, count: 7, columns: 4), 5)
        XCTAssertNil(MenuBarBarKeys.move(124, from: nil, count: 0, columns: 1))
        let names = ["ChatGPT", "Raycast", "Tailscale"]
        XCTAssertEqual(MenuBarBarKeys.match("ta", names: names), 2, "a start beats a middle")
        XCTAssertEqual(MenuBarBarKeys.match("cast", names: names), 1)
        XCTAssertNil(MenuBarBarKeys.match("zz", names: names))
    }

    func testBarFollowsTheSavedOrder() {
        func entry(_ bundle: String) -> MenuBarOverflowPanel.Entry {
            .init(item: MenuBarItem(pid: 1, ownerBundleID: bundle, ownerName: bundle, ordinal: 0, identifier: nil, title: bundle, canPress: true), bundle: bundle, icon: nil)
        }
        let byBundle = Dictionary(uniqueKeysWithValues: ["a", "b", "c", "d"].map { ($0, [entry($0)]) })
        let rows = MenuBarBarPlan.rows(groups: [], only: nil, eligible: ["a", "b", "c", "d"], byBundle: byBundle, order: ["c", "gone", "a"])
        XCTAssertEqual(rows[0].entries.map(\.bundle), ["c", "a", "b", "d"])
    }

    func testMergingKeepsAppsThatWereNotMoved() {
        XCTAssertEqual(MenuBarSavedOrder.merging(["c", "a"], into: ["a", "x", "c"]), ["c", "x", "a"])
        XCTAssertEqual(MenuBarSavedOrder.merging(["z"], into: ["a"]), ["a"])
    }

    func testArrangeGridRoundTripsEverySlot() {
        for width in [120.0, 260.0, 480.0] {
            let grid = MenuBarArrangeGrid(width: width)
            for count in 1...17 {
                for index in 0..<count { XCTAssertEqual(grid.index(at: grid.center(index, count: count), count: count), index, "\(width) \(count) \(index)") }
            }
        }
        let grid = MenuBarArrangeGrid(width: 480)
        XCTAssertEqual(grid.index(at: CGPoint(x: 2, y: 10), count: 3), 0, "left of a short line is its first slot")
        XCTAssertEqual(grid.center(2, count: 3).x, 480 - 17, "right aligned like the menu bar")
    }

    // MARK: The real panel, with mouse events handed to its icons

    @MainActor
    private func icons(in view: NSView) -> [MenuBarBarIconView] {
        (view as? MenuBarBarIconView).map { [$0] } ?? view.subviews.flatMap { icons(in: $0) }
    }

    @MainActor
    private func event(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @MainActor
    func testClickOpensDragReordersAndHoverNeverResizesTheBar() async throws {
        _ = NSApplication.shared
        let entries = ["a", "b", "c", "d"].map { name in
            MenuBarOverflowPanel.Entry(item: MenuBarItem(pid: 1, ownerBundleID: name, ownerName: name, ordinal: 0, identifier: nil, title: name, canPress: true), bundle: name, icon: nil)
        }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let bar = MenuBarOverflowPanel()
        var opened: [String] = [], orders: [[String]] = []
        bar.show([.init(title: nil, entries: entries)], below: nil, onReorder: { order, _ in orders.append(order) }) { entry, _ in opened.append(entry.bundle) }
        defer { bar.close(animated: false) }
        try await Task.sleep(for: .milliseconds(400))
        let window = try XCTUnwrap(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) })
        let content = try XCTUnwrap(window.contentView)
        func center(_ view: NSView) -> NSPoint { view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }
        let views = icons(in: content).sorted { center($0).x < center($1).x }
        XCTAssertEqual(views.count, 4)
        for view in views { XCTAssertTrue(content.hitTest(center(view)) === view, "each icon takes the clicks drawn on it") }
        let size = window.frame.size

        let first = center(views[0]), third = center(views[2])
        views[0].mouseDown(with: event(.leftMouseDown, first, in: window))
        views[0].mouseUp(with: event(.leftMouseUp, first, in: window))
        XCTAssertEqual(opened, ["a"])

        views[1].mouseDown(with: event(.leftMouseDown, center(views[1]), in: window))
        views[1].mouseDragged(with: event(.leftMouseDragged, NSPoint(x: center(views[1]).x, y: -60), in: window))
        opened = []
        views[1].mouseUp(with: event(.leftMouseUp, NSPoint(x: center(views[1]).x, y: -60), in: window))
        XCTAssertEqual(opened, [], "a drag is not a click")
        orders = []

        let start = center(views[0])
        views[0].mouseDown(with: event(.leftMouseDown, start, in: window))
        for step in 1...8 {
            let x = start.x + (third.x - start.x) * CGFloat(step) / 8
            views[0].mouseDragged(with: event(.leftMouseDragged, NSPoint(x: x, y: start.y), in: window))
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(center(views[0]).x, third.x, accuracy: 1.5, "the icon stays under the pointer")
        views[0].mouseUp(with: event(.leftMouseUp, third, in: window))
        XCTAssertEqual(orders, [["b", "c", "a", "d"]])

        views[3].onHover?(true)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(window.frame.size, size)
        bar.close(animated: false)
        XCTAssertNil(MenuBarOverflowPanel.shownFrame)
    }

    @MainActor
    func testUpdateWaitsForADragAndKeepsTheBarOpen() async throws {
        _ = NSApplication.shared
        func entry(_ name: String) -> MenuBarOverflowPanel.Entry {
            .init(item: MenuBarItem(pid: 1, ownerBundleID: name, ownerName: name, ordinal: 0, identifier: nil, title: name, canPress: true), bundle: name, icon: nil)
        }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let bar = MenuBarOverflowPanel()
        bar.show([.init(title: nil, entries: [entry("a"), entry("b")])], below: nil, onReorder: { _, _ in }) { _, _ in }
        defer { bar.close(animated: false) }
        try await Task.sleep(for: .milliseconds(400))
        let window = try XCTUnwrap(NSApp.windows.first { !before.contains(ObjectIdentifier($0)) })
        let top = window.frame.maxY, width = window.frame.width
        bar.update([.init(title: nil, entries: [entry("a"), entry("b"), entry("c")])])
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(icons(in: window.contentView!).count, 3)
        XCTAssertGreaterThan(window.frame.width, width)
        XCTAssertEqual(window.frame.maxY, top, accuracy: 0.5)
        XCTAssertEqual(MenuBarOverflowPanel.shownFrame, window.frame)
        XCTAssertLessThanOrEqual(window.frame.maxX, try XCTUnwrap(NSScreen.main).visibleFrame.maxX, "grows without leaving the display")
    }
}
