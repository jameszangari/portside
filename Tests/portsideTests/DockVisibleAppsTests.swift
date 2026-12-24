import AppKit
import SwiftUI
import XCTest
@testable import portside

final class DockVisibleAppsTests: XCTestCase {
    private var time: TimeInterval = 100
    private var reads = 0
    private var apps = ["Mail", "Notes"]

    private func makeList() -> KeptList<String> {
        KeptList(read: { self.reads += 1; return self.apps }, now: { self.time })
    }

    func testReadsOnceWhileFresh() {
        let list = makeList()
        for _ in 0..<5 {
            XCTAssertEqual(list.current(), ["Mail", "Notes"])
            time += 1
        }
        XCTAssertEqual(reads, 1)
    }

    func testAChangeWithoutANoticeIsSeenAfterAWhile() {
        let list = makeList()
        _ = list.current()
        apps.append("Agent")
        time += KeptList<String>.keep
        XCTAssertEqual(list.current(), ["Mail", "Notes", "Agent"])
    }

    func testALaunchIsSeenAtOnceAndReadOftenUntilItSettles() {
        let list = makeList()
        _ = list.current()
        apps.append("New")
        list.invalidate()
        XCTAssertEqual(list.current(), ["Mail", "Notes", "New"])
        // It turns out to be a menu bar app a moment later.
        apps.removeLast()
        time += 2
        XCTAssertEqual(list.current(), ["Mail", "Notes"])
        time += KeptList<String>.settling
        let before = reads
        _ = list.current()
        time += 5
        _ = list.current()
        XCTAssertLessThanOrEqual(reads - before, 1)
    }

    func testAChangeDuringAReadIsNotLost() {
        var list: KeptList<String>!
        var first = true
        list = KeptList(read: {
            defer { first = false }
            if first { list.invalidate(); return ["old"] }
            return ["new"]
        }, now: { self.time })
        XCTAssertEqual(list.current(), ["old"])
        XCTAssertEqual(list.current(), ["new"])
    }

    func testListsTheSameAppsAsAFullRead() {
        let full = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        XCTAssertEqual(Set(DockVisibleApps.current()), Set(full))
    }
}

final class WindowVisibilityTests: XCTestCase {
    func testOnAppearRunsForTheFirstWindowOnly() {
        let visibility = WindowVisibility()
        var appeared = 0
        visibility.onAppear = { appeared += 1 }
        let dock = NSObject(), settings = NSObject()
        visibility.set(true, for: dock)
        visibility.set(true, for: settings)
        XCTAssertEqual(appeared, 1)
        visibility.set(false, for: dock)
        XCTAssertTrue(visibility.isVisible)
        visibility.set(false, for: settings)
        XCTAssertFalse(visibility.isVisible)
        visibility.set(true, for: dock)
        XCTAssertEqual(appeared, 2)
    }

    @MainActor
    func testAViewInNoVisibleWindowIsNotVisible() {
        let visibility = WindowVisibility()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 40, height: 40), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = WindowVisibilityView(visibility)
        XCTAssertFalse(visibility.isVisible)
    }
}
