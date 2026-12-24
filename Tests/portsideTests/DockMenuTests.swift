import AppKit
import SwiftUI
import XCTest
@testable import portside

/// The dock's right-click menus: Option and Command items, what is copied
/// from the native Dock, and the Match Dock background.
@MainActor
final class DockMenuTests: XCTestCase {
    /// Menus need the app object, also when a test runs in its own process.
    override func setUp() async throws { _ = NSApplication.shared }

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

    func testLookOverOtherWindows() {
        var dock = DockLook(cornerRadius: 30)
        dock.background.style = .solid
        dock.background.solid.opacity = 0.4
        dock.background.solid.blur = false
        dock.background.glass.blurRadius = 0
        let look = dock.overWindows(largestCorner: PortsideStyle.menuCorner)
        XCTAssertEqual(look.cornerRadius, PortsideStyle.menuCorner)
        XCTAssertTrue(look.background.solid.blur, "text behind must not show through")
        XCTAssertEqual(look.background.glass.blurRadius, GlassBackground().blurRadius)
        XCTAssertEqual(dock.overWindows().cornerRadius, 30)
        XCTAssertEqual(DockLook(cornerRadius: 20).overWindows(), DockLook(cornerRadius: 20), "the default is left alone")
    }

    func testLookChangesFollowTheModel() {
        let model = DockModel()
        var seen: [DockLook] = []
        let watching = model.lookChanges.sink { seen.append($0) }
        XCTAssertEqual(seen, [model.look], "the current look first")
        model.setCornerRadius(9, persist: false)
        model.updateBackground(persist: false) { $0.style = .solid }
        XCTAssertEqual(seen.map(\.cornerRadius).last, 9)
        XCTAssertEqual(seen.last, model.look)
        XCTAssertEqual(seen.count, 3)
        watching.cancel()
    }

    func testMenuTextSuitsTheStyleInSubmenusToo() {
        var look = DockLook(cornerRadius: 12)
        look.background.style = .solid
        look.background.solid.opacity = 1
        look.background.solid.color = PaletteColor(base: RGBAColor(red: 1, green: 1, blue: 1, alpha: 1))
        let menu = NSMenu()
        let submenu = NSMenu()
        menu.addItem(withTitle: "Options", action: nil, keyEquivalent: "").submenu = submenu
        let backdrop = PortsideMenuBackdrop(look: look)
        backdrop.start(menu)
        backdrop.stop()
        XCTAssertEqual(menu.appearance?.name, .aqua, "black text on white, also in Dark mode")
        XCTAssertEqual(submenu.appearance?.name, .aqua)
    }

    func testOnlyThePortsideLogoMenuIsStyledByItself() {
        let logo = NSMenu()
        logo.addItem(withTitle: "Portside", action: nil, keyEquivalent: "")
        XCTAssertTrue(PortsideStatusMenuStyler.isStatusMenu(logo))
        let main = NSMenu()
        main.addItem(withTitle: "Portside", action: nil, keyEquivalent: "").submenu = NSMenu()
        XCTAssertFalse(PortsideStatusMenuStyler.isStatusMenu(main), "the app's main menu stays native")
        XCTAssertFalse(PortsideStatusMenuStyler.isStatusMenu(NSMenu()))
    }

    func testBackdropReplacesTheGlassAndLeavesOtherWindowsAlone() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 80), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        XCTAssertFalse(PortsideMenuBackdrop.apply(DockLook(cornerRadius: 12), to: window))
        XCTAssertEqual(window.contentView?.subviews.count, 0)

        let rows = NSView()
        let glass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: 100, height: 80))
        glass.contentView = rows
        window.contentView?.addSubview(glass)
        XCTAssertTrue(PortsideMenuBackdrop.apply(DockLook(cornerRadius: 12), to: window))
        XCTAssertTrue(glass.isHidden)
        XCTAssertEqual(rows.frame, glass.frame)
        XCTAssertTrue(window.contentView?.subviews.last === rows, "rows on top of the background")
    }
}
