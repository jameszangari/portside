import AppKit
import SwiftUI
import XCTest
@testable import portside

/// The dock's right-click menus: Option and Command items, what is copied
/// from the native Dock, and the Match Dock background.
@MainActor
final class DockMenuTests: XCTestCase {
    private func titles(_ state: AppTileMenu.RunningState, holding flags: NSEvent.ModifierFlags = []) -> [String] {
        let menu = menu(state)
        let hidden = menu.hiddenAlternates(for: flags)
        return menu.items.filter { item in !(item is MenuSpacerItem) && !hidden.contains { $0 === item } }.map(\.title)
    }

    private func menu(_ state: AppTileMenu.RunningState, perform: @escaping (AppTileMenu.RunningAction) -> Void = { _ in }) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        AppTileMenu.runningItems(state, perform: perform).forEach(menu.addItem)
        return menu
    }

    func testModifiersSwapHideAndQuit() {
        XCTAssertEqual(titles(.init()), ["Hide", "Quit"])
        XCTAssertEqual(titles(.init(), holding: .option), ["Hide Others", "Force Quit"])
        XCTAssertEqual(titles(.init(), holding: .command), ["Hide", "Relaunch"])
        XCTAssertEqual(titles(.init(isHidden: true)), ["Show", "Quit"])
    }

    func testFinderRelaunchesAndNeverQuits() {
        XCTAssertEqual(titles(.init(isFinder: true)), ["Hide"])
        XCTAssertEqual(titles(.init(isFinder: true), holding: .option), ["Hide Others", "Relaunch"])
        XCTAssertEqual(titles(.init(isFinder: true), holding: .command), ["Hide", "Relaunch"])
        XCTAssertFalse(menu(.init(isFinder: true)).items.contains { $0.title.contains("Quit") })
    }

    func testAnUnresponsiveAppNeedsNoModifier() {
        XCTAssertEqual(titles(.init(isResponding: false)), ["Hide", "Force Quit"])
        XCTAssertEqual(titles(.init(isFinder: true, isResponding: false)), ["Hide", "Relaunch"])
    }

    func testEachItemRunsItsOwnAction() {
        var ran: [AppTileMenu.RunningAction] = []
        let menu = menu(.init()) { ran.append($0) }
        menu.items.indices.forEach(menu.performActionForItem)
        XCTAssertEqual(ran, [.hide, .hideOthers, .quit, .forceQuit, .relaunch])
    }

    /// Measuring once moved every alternate to the end of the menu, away from
    /// the item it replaces, which broke the Option items.
    func testMeasuringKeepsTheOrder() {
        for flags in [NSEvent.ModifierFlags(), .option, .command] {
            let menu = menu(.init())
            let before = menu.items
            let opening = menu.openingSize(for: flags)
            XCTAssertEqual(menu.items, before)
            XCTAssertLessThan(opening.height, menu.size.height)
        }
        let finder = menu(.init(isFinder: true))
        XCTAssertGreaterThan(finder.openingSize(for: .option).height, finder.openingSize(for: []).height)
    }

    // MARK: Native part

    private let strings = ["OPTIONS": "Optionen", "SHOW_ALL_WINDOWS": "Alle Fenster", "HIDE": "Ausblenden"]

    private func count(_ titles: [String], submenus: Set<Int> = []) -> Int? {
        NativeDockMenu.copyableCount(titles: titles, hasSubmenu: titles.indices.map(submenus.contains)) { self.strings[$0] }
    }

    func testCopiesOnlyAboveTheDocksOwnItems() {
        XCTAssertEqual(count(["Window", "", "Optionen", "", "Alle Fenster", "Ausblenden"], submenus: [2]), 2)
        XCTAssertEqual(count(["Window", "New", "", "Alle Fenster", "Ausblenden"]), 3, "Finder without Options")
        XCTAssertEqual(count(["Window", "Playlists", "", "Alle Fenster"], submenus: [1]), 3, "an app's own submenu is not Options")
        XCTAssertEqual(count(["Window", "?", "Beenden"], submenus: [1]), 1, "unknown language: by shape")
        XCTAssertNil(count(["Window", "Beenden"]))
    }

    func testOnlyRecentsGetIcons() {
        let titles: [String?] = ["Projects", "Downloads", nil, "New Finder Window", "Find\u{2026}", nil, "Music", "Song.als", "Downloads"]
        let expected = [false, false, false, false, false, false, true, true, true]
        let checked = titles.map { $0 == "Projects" }
        let unchecked = titles.map { _ in false }
        XCTAssertEqual(NativeDockMenu.recents(titles: titles, marked: checked, windows: ["Downloads"]), expected)
        XCTAssertEqual(NativeDockMenu.recents(titles: titles, marked: unchecked, windows: ["Downloads"]), expected)
        XCTAssertEqual(NativeDockMenu.recents(titles: ["Song.als", nil, "Notes"], marked: [false, false, false], windows: ["Notes"]),
                       [true, false, false], "recents above the windows")
    }

    func testReadsTheDocksOwnTitles() {
        for key in ["OPTIONS", "SHOW_ALL_WINDOWS", "HIDE", "SHOW", "APPLICATION_NOT_RESPONDING"] {
            XCTAssertFalse(NativeDockMenu.dockString(key)?.isEmpty ?? true, key)
        }
    }

    // MARK: Style

    func testMatchDockLook() {
        var dock = DockLook(cornerRadius: 30)
        dock.background.style = .solid
        dock.background.solid.opacity = 0.4
        dock.background.solid.blur = false
        XCTAssertNil(DockMenuStyle.system.look(dock: dock))
        let look = DockMenuStyle.dock.look(dock: dock)
        XCTAssertEqual(look?.cornerRadius, DockMenuStyle.largestCorner)
        XCTAssertEqual(look?.background.solid.blur, true)
    }

    func testStyleIsSavedAndDefaultsToSystem() throws {
        let fresh = try JSONDecoder().decode(DockModel.self, from: Data("{}".utf8))
        XCTAssertEqual(fresh.menuStyle, .system)
        let model = try JSONDecoder().decode(DockModel.self, from: Data(#"{"menuStyle":"dock"}"#.utf8))
        XCTAssertEqual(model.menuStyle, .dock)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(model)) as? [String: Any]
        XCTAssertEqual(json?["menuStyle"] as? String, "dock")
    }

    func testBackdropReplacesTheGlassAndLeavesOtherWindowsAlone() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 80), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        XCTAssertFalse(DockMenuBackdrop.apply(DockLook(cornerRadius: 12), to: window))
        XCTAssertEqual(window.contentView?.subviews.count, 0)

        let rows = NSView()
        let glass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: 100, height: 80))
        glass.contentView = rows
        window.contentView?.addSubview(glass)
        XCTAssertTrue(DockMenuBackdrop.apply(DockLook(cornerRadius: 12), to: window))
        XCTAssertTrue(glass.isHidden)
        XCTAssertEqual(rows.frame, glass.frame)
        XCTAssertTrue(window.contentView?.subviews.last === rows, "rows on top of the background")
    }
}
