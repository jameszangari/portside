import XCTest
@testable import portside

/// The layout editor's Visible section against what macOS really draws.
@MainActor
final class MenuBarDrawnOrderTests: XCTestCase {
    private static let own: pid_t = 9
    private static let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    private nonisolated static func app(_ name: String, pid: pid_t, x: Double) -> MenuBarSlot {
        let item = MenuBarItem(pid: pid, ownerBundleID: "com.example.\(name)", ownerName: name, ordinal: 0, identifier: nil, title: name, canPress: true)
        return MenuBarSlot(item: item, minX: x, maxX: x + 24, midY: 16, reachable: true)
    }

    private nonisolated static func drawn(_ pid: pid_t, _ x: Double, _ identifier: String? = nil, _ title: String? = nil) -> MenuBarDrawnOwners.Item {
        .init(pid: pid, frame: CGRect(x: x, y: 0, width: 24, height: 33), isOverflowControl: false, identifier: identifier.map { "com.apple.menuextra.\($0)" }, title: title)
    }

    /// Items as they stand; a drag puts one beside another, like macOS does.
    private final class Bar: MenuBarMover, @unchecked Sendable {
        let lock = NSLock()
        var apps: [MenuBarSlot]
        var items: [MenuBarDrawnOwners.Item]
        var drags = 0
        /// Reads that find nothing drawn, as while macOS restarts the bar.
        var blankReads = 0
        init(_ apps: [MenuBarSlot], _ items: [MenuBarDrawnOwners.Item]) { self.apps = apps; self.items = items }

        func slots() -> [MenuBarSlot]? {
            lock.withLock {
                blankReads -= 1
                return MenuBarDrawnSlots.merge(apps, drawn: blankReads >= 0 ? [] : items, display: MenuBarDrawnOrderTests.display, own: MenuBarDrawnOrderTests.own, ownBundle: "com.james.portside")
            }
        }

        func drag(_ slot: MenuBarSlot, onto target: MenuBarSlot, side: MenuBarDropSide) -> Bool {
            lock.withLock {
                drags += 1
                let from = items.firstIndex { $0.frame.minX == slot.minX }!
                let x = side == .before ? target.minX - 1 : target.maxX + 1
                let old = items[from]
                items[from] = .init(pid: old.pid, frame: CGRect(x: x, y: 0, width: 24, height: 33), isOverflowControl: false, identifier: old.identifier, title: old.title)
                if let app = apps.firstIndex(where: { $0.id == slot.id }) {
                    apps[app] = MenuBarSlot(item: slot.item, minX: x, maxX: x + 24, midY: 16, reachable: true)
                }
                return true
            }
        }
    }

    private final class Shelf: MenuBarLayoutBars {
        var isRunning = true, alwaysHiddenEnabled = false, hidesByMembership = true
        var mode = MenuBarShelf.Mode.hidden
        var onFailOpen: (@MainActor () -> Void)?
        func barFrames() -> MenuBarBars? { nil }
        func setAlwaysHidden(_ on: Bool) { alwaysHiddenEnabled = on }
        func openForLayout() {}
        func closeAfterLayout() {}
        func hide() {}
    }

    /// Recorder, ChatGPT, Now Playing, Portside, Sound, Wi-Fi, Battery, Focus,
    /// Control Center, Clock; Splice hidden, with the frame it last had.
    private func bar() -> Bar {
        Bar([Self.app("recorder", pid: 1, x: 100), Self.app("chat", pid: 2, x: 140), Self.app("splice", pid: 3, x: 260)], [
            Self.drawn(7, 580, "clock", "Clock"), Self.drawn(7, 420, "battery", "Battery"), Self.drawn(7, 300, "sound", "Sound"),
            Self.drawn(7, 340, "wifi", "Wi-Fi, connected, 3 bars"), Self.drawn(7, 460, "focusmode", "Focus"), Self.drawn(7, 500, "controlcenter", "Control Center"),
            Self.drawn(7, 180, "now-playing", "Now Playing"), Self.drawn(1, 100), Self.drawn(2, 140), Self.drawn(Self.own, 220),
            // The same bar again, on a second display.
            Self.drawn(7, 2100, "battery", "Battery"), Self.drawn(Self.own, 2000),
        ])
    }

    private func make(_ bar: Bar, saved: [String: MenuBarSection] = [:]) -> MenuBarLayoutService {
        let defaults = UserDefaults(suiteName: "portside.drawn.\(UUID().uuidString)")!
        for (name, section) in saved { MenuBarLayoutStore(defaults: defaults).set(section, for: "com.example.\(name):#0") }
        let reorder = MenuBarReorderService(mover: bar, defaults: defaults, settle: .milliseconds(1), osMajor: 27)
        reorder.activate()
        let layout = MenuBarLayoutService(reorder: reorder, shelf: Shelf(), defaults: defaults, settle: .milliseconds(1), osMajor: 27)
        layout.currentBundle = "com.james.portside"
        layout.redrawDelay = .milliseconds(20)
        layout.activate()
        return layout
    }

    private func visible(_ layout: MenuBarLayoutService) -> [String] {
        layout.rows.filter { $0.isListed && $0.section == .visible }.map(\.slot.item.displayTitle)
    }

    func testVisibleListsExactlyWhatTheBarShowsInItsOrder() async {
        let layout = make(bar(), saved: ["splice": .hidden])
        await layout.beginEditing()
        XCTAssertEqual(visible(layout), ["recorder", "chat", "Now Playing", "Portside", "Sound", "Wi-Fi", "Battery", "Focus", "Control Center", "Clock"])
        XCTAssertEqual(layout.stillShownNames, [])
        XCTAssertEqual(layout.rows.first { $0.slot.item.displayTitle == "Focus" }?.canDrag, false)
    }

    func testAnIconMacOSKeepsShowingIsNamed() async {
        let layout = make(bar(), saved: ["splice": .hidden, "chat": .hidden])
        await layout.beginEditing()
        XCTAssertFalse(visible(layout).contains("chat"))
        XCTAssertEqual(layout.stillShownNames, ["chat"])
    }

    func testAVisibleAppThatIsNotDrawnIsOffScreen() async {
        let layout = make(bar())
        await layout.beginEditing()
        XCTAssertFalse(visible(layout).contains("splice"))
        XCTAssertEqual(layout.rows.filter(\.isOffScreen).map(\.slot.item.displayTitle), ["splice"])
    }

    func testAnIconGoesBesideApplesAndAFixedOneStays() async {
        let bar = bar()
        let layout = make(bar, saved: ["splice": .hidden])
        await layout.beginEditing()
        func order(_ names: [String]) -> [String] { names.map { name in layout.rows.first { $0.slot.item.displayTitle == name }!.id } }
        let chat = order(["chat"])[0]
        let result = await layout.arrange(chat, into: .visible, order: order(["recorder", "Now Playing", "Portside", "Sound", "chat", "Wi-Fi", "Battery", "Focus", "Control Center", "Clock"]))
        guard case .success = result else { return XCTFail("\(result)") }
        XCTAssertEqual(bar.drags, 1)
        XCTAssertEqual(visible(layout), ["recorder", "Now Playing", "Portside", "Sound", "chat", "Wi-Fi", "Battery", "Focus", "Control Center", "Clock"])
        let clock = order(["Clock"])[0]
        guard case .failure = await layout.arrange(clock, into: .visible, order: order(["Clock", "recorder"])) else { return XCTFail("the clock cannot move") }
        XCTAssertEqual(bar.drags, 1)
    }

    func testAnIconJustMadeVisibleIsListedUntilTheBarIsReadAgain() async throws {
        let bar = bar()
        let layout = make(bar, saved: ["splice": .hidden])
        await layout.beginEditing()
        _ = await layout.drop("com.example.splice:#0", into: .visible)
        XCTAssertEqual(visible(layout).first, "splice")
        bar.lock.withLock { bar.items.append(Self.drawn(3, 260)) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(Array(visible(layout).prefix(5)), ["recorder", "chat", "Now Playing", "Portside", "splice"], "then where macOS drew it")
    }

    func testABarThatIsRestartingNeverReplacesTheList() async throws {
        let world = bar()
        let layout = make(world)
        await layout.beginEditing()
        let before = visible(layout)
        world.lock.withLock { world.blankReads = 5 }
        // Edits in a row: each one drops the read still waiting for the bar.
        for _ in 0..<3 {
            layout.rereadSoon()
            try await Task.sleep(for: .milliseconds(23))
        }
        XCTAssertEqual(visible(layout), before)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(visible(layout), before)
    }

    // MARK: Portside's icon at the left end

    func testPortsidesIconGoesBackToTheLeftEndOnlyWhenSomethingIsLeftOfIt() async throws {
        let own = getpid()
        let layout = make(bar())
        layout.controlDelay = .milliseconds(1)
        let crowded = [Self.drawn(1, 100), Self.drawn(own, 480), Self.drawn(7, 500, "controlcenter")]
        let first = [Self.drawn(own, 480), Self.drawn(7, 500, "controlcenter")]
        var moves = 0
        layout.controlPlace = { (CGRect(x: 480, y: 0, width: 24, height: 33), 0...1728) }
        layout.moveControl = { moves += 1 }
        layout.drawnItems = { first }
        layout.keepControlAtEnd()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(moves, 0, "already there")
        layout.moveControl = { [weak layout] in moves += 1; layout?.drawnItems = { first } }
        layout.drawnItems = { crowded }
        layout.keepControlAtEnd()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(moves, 1)
        // A bar that ignores the move is not asked forever.
        layout.moveControl = { moves += 1 }
        layout.drawnItems = { crowded }
        layout.keepControlAtEnd()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(moves, 3)
    }

    func testALiveActivityLeftOfPortsidesIconIsNotInTheWay() {
        var pill = Self.drawn(7, 440)
        pill.identifier = "live-activity-pill-com.apple.chrono.WidgetRenderer-Activities"
        let own = Self.drawn(getpid(), 480)
        XCTAssertEqual(MenuBarControlPlace.isCrowded(control: own.frame, items: [pill, own], display: 0...1728, own: getpid()), false)
    }

    func testEachMoveUsesANameMacOSHasNoPlaceFor() {
        let defaults = UserDefaults(suiteName: "portside.place.\(UUID().uuidString)")!
        let before = MenuBarControlPlace.saved(defaults)
        MenuBarControlPlace.advance(defaults)
        let after = MenuBarControlPlace.saved(defaults)
        XCTAssertNotEqual(before.name, after.name)
        XCTAssertGreaterThan(after.position, before.position)
    }

    func testCrowdingLooksAtOneDisplayAndSkipsTheOverflowChevron() {
        let control = CGRect(x: 2000, y: 0, width: 24, height: 33)
        let chevron = MenuBarDrawnOwners.Item(pid: 7, frame: CGRect(x: 1900, y: 0, width: 24, height: 33), isOverflowControl: true)
        let items = [Self.drawn(1, 100), chevron, Self.drawn(Self.own, 2000), Self.drawn(1, 2040)]
        XCTAssertEqual(MenuBarControlPlace.isCrowded(control: control, items: items, display: 1728...3456, own: Self.own), false)
        XCTAssertEqual(MenuBarControlPlace.isCrowded(control: control, items: items + [Self.drawn(2, 1950)], display: 1728...3456, own: Self.own), true)
        XCTAssertNil(MenuBarControlPlace.isCrowded(control: control, items: [Self.drawn(1, 2040)], display: 1728...3456, own: Self.own), "not drawn")
    }

    func testThePortsideRowIsTheLogoWhenBothIconsAreOnTheBar() {
        let slots = MenuBarDrawnSlots.merge([], drawn: [Self.drawn(Self.own, 50), Self.drawn(1, 100), Self.drawn(Self.own, 220)], display: Self.display, own: Self.own, ownBundle: "com.james.portside")
        XCTAssertEqual(slots.map(\.minX), [220])
    }
}
