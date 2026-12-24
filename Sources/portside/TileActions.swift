import AppKit
import ApplicationServices
import SwiftUI
import os.log

private let actionsLogger = Logger(subsystem: "com.james.portside", category: "TileActions")

/// Native-Dock modifier clicks on app tiles (strip tiles and group grid cells).
///
/// - Cmd-click: reveal the app in Finder. No launch, no bounce.
/// - Option-click: switch to the app and hide the app that was frontmost.
/// - Cmd+Option-click: switch to the app and hide every other regular app.
enum TileClick {
    enum Kind: Equatable {
        case open
        case reveal
        case hideFrontmost
        case hideOthers
    }

    static func kind(for flags: NSEvent.ModifierFlags) -> Kind {
        let command = flags.contains(.command)
        let option = flags.contains(.option)
        if command && option { return .hideOthers }
        if command { return .reveal }
        if option { return .hideFrontmost }
        return .open
    }

    /// Runs `open` (the tile's normal launch or activate, with the bounce if
    /// it applies) unless the click is a Cmd-click. `open` takes a callback
    /// to run once the app is up, which does the hiding. The apps to hide are
    /// worked out now, before the switch changes who is frontmost.
    static func perform(_ app: PinnedApp, running: NSRunningApplication?, flags: NSEvent.ModifierFlags,
                        open: (_ afterOpen: ((NSRunningApplication?) -> Void)?) -> Void) {
        let kind = kind(for: flags)
        if kind == .reveal {
            actionsLogger.info("cmd-click: revealing \(app.displayName, privacy: .public) in Finder")
            NSWorkspace.shared.activateFileViewerSelecting([app.url])
            return
        }
        guard kind != .open else { return open(nil) }

        let victims = appsToHide(kind, clicked: app, running: running)
        actionsLogger.info("\(kind == .hideOthers ? "cmd+option" : "option", privacy: .public)-click: \(app.displayName, privacy: .public), hiding \(victims.count) app(s)")
        open { _ in
            for victim in victims { victim.hide() }
        }
    }

    /// Regular apps other than Portside and the clicked app. For Option-click
    /// that is only the frontmost one.
    private static func appsToHide(_ kind: Kind, clicked: PinnedApp, running: NSRunningApplication?) -> [NSRunningApplication] {
        let me = ProcessInfo.processInfo.processIdentifier
        func isClicked(_ other: NSRunningApplication) -> Bool {
            if let running, other.processIdentifier == running.processIdentifier { return true }
            if let id = clicked.bundleIdentifier, other.bundleIdentifier == id { return true }
            return other.bundleURL?.path == clicked.path
        }
        func hideable(_ other: NSRunningApplication) -> Bool {
            other.processIdentifier != me && other.activationPolicy == .regular && !other.isHidden
                && !other.isTerminated && !isClicked(other)
        }
        switch kind {
        case .hideFrontmost:
            if let front = NSWorkspace.shared.frontmostApplication, hideable(front) { return [front] }
            return []
        case .hideOthers:
            return NSWorkspace.shared.runningApplications.filter(hideable)
        case .open, .reveal:
            return []
        }
    }
}

// MARK: - Context menu

/// Builds the right-click menu of an app tile. AppKit rather than SwiftUI's
/// `.contextMenu` because only NSMenu supports alternate items (Option turns
/// Quit into Force Quit).
enum AppTileMenu {
    struct Context {
        let app: PinnedApp
        let running: NSRunningApplication?
        /// Pinned in the strip (or a group member), so it can be removed.
        let isPinned: Bool
        let dockModel: DockModel
        /// Items that come first, for the group grid ("Remove from Group").
        var leading: [(title: String, action: () -> Void)] = []
        /// Offer "Keep in Dock"/"Remove from Dock" and "Add to Group".
        var offersDockItems = true
        /// The tile's own launch, with its bounce. "Open", while not running.
        var onOpen: (() -> Void)?
    }

    static func build(_ context: Context) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let model = context.dockModel
        let app = context.app
        // Prefer the tile's running instance; fall back so group cells still
        // get Hide / Quit if the strip's cache briefly lags.
        let running = context.running ?? Self.runningInstance(of: app)
        // AXShowMenu on the Dock fights Portside when it is the active app
        // (Settings or About open): the Dock flash steals key focus and the
        // tile menu never sticks. Skip the native section until Portside is
        // accessory again; Portside items and Hide / Quit still appear.
        let native = NSApp.isActive ? nil : NativeDockMenu.snapshot(of: app)

        // Native top section: recents (with icons), windows, New Window, and
        // the app's own dock actions. Same order as the macOS Dock menu.
        if let native {
            for entry in native.entries {
                menu.addItem(menuItem(for: entry, in: native))
            }
            if !native.entries.isEmpty { menu.addItem(.separator()) }
        } else if !AXIsProcessTrusted() {
            menu.addItem(ClosureMenuItem("Show Windows and Recents...") {
                AccessibilityTrust.shared.requestAccess(forFeature: "showing an app's windows and recent documents")
            })
            menu.addItem(.separator())
        }

        for item in context.leading {
            menu.addItem(ClosureMenuItem(item.title, item.action))
        }

        // Same place and contents as the native Dock's Options, then the one
        // Portside addition that needs its own submenu.
        menu.addItem(optionsItem(context))

        if context.offersDockItems {
            let groupItem = NSMenuItem(title: "Add to Group", action: nil, keyEquivalent: "")
            let groupMenu = NSMenu()
            groupMenu.autoenablesItems = false
            for group in model.groups {
                groupMenu.addItem(ClosureMenuItem(group.name) { model.addToGroup(app, groupID: group.id) })
            }
            if !model.groups.isEmpty { groupMenu.addItem(.separator()) }
            groupMenu.addItem(ClosureMenuItem("New Group") { model.createGroup(with: app) })
            groupItem.submenu = groupMenu
            menu.addItem(groupItem)
        }

        if let running {
            menu.addItem(.separator())
            if let native {
                menu.addItem(ClosureMenuItem("Show All Windows") { native.showAllWindows() })
            } else if let tile = NativeDockMenu.tileIfTrusted(for: app) {
                menu.addItem(ClosureMenuItem("Show All Windows") {
                    AXUIElementPerformAction(tile, "AXShowExpose" as CFString)
                })
            }
            let state = RunningState(isFinder: app.bundleIdentifier == AppRelaunch.finderID, isHidden: running.isHidden,
                                     isResponding: native?.isResponding ?? true)
            for item in runningItems(state, perform: { perform($0, on: running, app: app, state: state) }) { menu.addItem(item) }
        } else if let onOpen = context.onOpen {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Open", onOpen))
        }
        return menu
    }

    // MARK: Hide and Quit

    struct RunningState {
        var isFinder = false
        var isHidden = false
        var isResponding = true
    }

    enum RunningAction { case show, hide, hideOthers, quit, forceQuit, relaunch }

    /// The bottom of a running app's menu. As in the native Dock, Option turns
    /// Hide into Hide Others and Quit into Force Quit, Finder has no Quit and
    /// shows Relaunch while Option is held, and an app that stopped responding
    /// offers Force Quit (or Relaunch) right away. Portside's own: Command
    /// turns Quit into Relaunch.
    static func runningItems(_ state: RunningState, perform: @escaping (RunningAction) -> Void) -> [NSMenuItem] {
        func item(_ title: String, _ action: RunningAction, holding modifier: NSEvent.ModifierFlags? = nil) -> NSMenuItem {
            let item = ClosureMenuItem(title) { perform(action) }
            if let modifier { item.makeAlternate(holding: modifier) }
            return item
        }
        var items = [
            state.isHidden ? item("Show", .show) : item("Hide", .hide),
            item("Hide Others", .hideOthers, holding: .option),
        ]
        switch (state.isFinder, state.isResponding) {
        case (true, true):
            items += [MenuSpacerItem(), item("Relaunch", .relaunch, holding: .option), item("Relaunch", .relaunch, holding: .command)]
        case (true, false):
            items.append(item("Relaunch", .relaunch))
        case (false, true):
            items += [item("Quit", .quit), item("Force Quit", .forceQuit, holding: .option), item("Relaunch", .relaunch, holding: .command)]
        case (false, false):
            items += [item("Force Quit", .forceQuit), item("Relaunch", .relaunch, holding: .command)]
        }
        return items
    }

    private static func perform(_ action: RunningAction, on running: NSRunningApplication, app: PinnedApp, state: RunningState) {
        switch action {
        case .show: running.unhide()
        case .hide: running.hide()
        case .hideOthers:
            let me = ProcessInfo.processInfo.processIdentifier
            for other in NSWorkspace.shared.runningApplications
            where other.processIdentifier != me
                && other.processIdentifier != running.processIdentifier
                && other.activationPolicy == .regular
                && !other.isHidden
                && !other.isTerminated {
                other.hide()
            }
        case .quit: running.terminate()
        case .forceQuit:
            actionsLogger.info("force quitting \(app.displayName, privacy: .public)")
            running.forceTerminate()
        case .relaunch:
            // Finder ignores a normal quit; an app that hangs cannot answer one.
            AppRelaunch.relaunch(running, url: running.bundleURL ?? app.url, force: state.isFinder || !state.isResponding)
        }
    }

    /// Native-style Options submenu, owned by Portside so Keep/Remove and
    /// Open at Login change this dock, not the macOS one.
    private static func optionsItem(_ context: Context) -> NSMenuItem {
        let model = context.dockModel
        let app = context.app
        let options = NSMenuItem(title: "Options", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        if context.offersDockItems {
            if context.isPinned {
                submenu.addItem(ClosureMenuItem("Remove from Dock") { model.unpin(app) })
            } else {
                submenu.addItem(ClosureMenuItem("Keep in Dock") { model.pin(app) })
            }
        } else if context.isPinned {
            submenu.addItem(ClosureMenuItem("Remove from Dock") { model.unpin(app) })
        }

        if !submenu.items.isEmpty { submenu.addItem(.separator()) }

        // macOS always opens Finder at login, so the native menu leaves it out.
        if app.bundleIdentifier != AppRelaunch.finderID {
            let openAtLogin = ClosureMenuItem("Open at Login") {
                let want = !AppLoginItem.isEnabled(for: app)
                if let error = AppLoginItem.setEnabled(want, for: app) {
                    AppLoginItem.presentError(error)
                }
            }
            openAtLogin.state = AppLoginItem.isEnabled(for: app) ? .on : .off
            submenu.addItem(openAtLogin)
        }

        submenu.addItem(ClosureMenuItem("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([app.url])
        })

        if app.bundleIdentifier != nil, model.activityIcons.working {
            let watched = model.watchesWorking(app)
            let working = ClosureMenuItem("Show Working Icon") { model.setWatchesWorking(app, !watched) }
            working.state = watched ? .on : .off
            submenu.addItem(.separator())
            submenu.addItem(working)
        }

        options.submenu = submenu
        return options
    }

    /// One line copied from the native Dock's menu: a separator, a recent
    /// with an icon, a window with a check, or an app action.
    static func menuItem(for entry: NativeDockMenu.Entry, in native: NativeDockMenu.Snapshot) -> NSMenuItem {
        guard let title = entry.title else { return .separator() }
        let item = ClosureMenuItem(NativeDockMenu.displayTitle(title)) { native.press(entry) }
        item.isEnabled = entry.isEnabled
        item.state = entry.isMarked ? .on : .off
        item.image = NativeDockMenu.icon(for: entry)
        return item
    }

    private static func runningInstance(of app: PinnedApp) -> NSRunningApplication? {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.first { running in
            guard running.processIdentifier != me, running.activationPolicy == .regular, !running.isTerminated else {
                return false
            }
            if let id = app.bundleIdentifier, running.bundleIdentifier == id { return true }
            return running.bundleURL?.path == app.path
        }
    }
}

/// Menu item that runs a closure. The menu owns its items, so the closure
/// lives as long as the menu does.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        // NSMenuItem starts out with Command here, which would make a Command
        // alternate identical to the item it stands in for.
        keyEquivalentModifierMask = []
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { handler() }
}

/// Takes no room. Holds the place an alternate needs before it, for an item
/// that only shows while a modifier is held (Finder's Relaunch).
final class MenuSpacerItem: NSMenuItem {
    init() {
        super.init(title: "", action: nil, keyEquivalent: "")
        keyEquivalentModifierMask = []
        isEnabled = false
        view = NSView(frame: .zero)
        view?.setAccessibilityElement(false)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

extension NSMenuItem {
    /// Shows in place of the item above while `modifier` is held.
    func makeAlternate(holding modifier: NSEvent.ModifierFlags) {
        keyEquivalentModifierMask = modifier
        isAlternate = true
    }
}

extension NSMenu {
    /// Items not on screen with these modifiers: each item and the alternates
    /// after it show only one of them.
    func hiddenAlternates(for flags: NSEvent.ModifierFlags) -> [NSMenuItem] {
        let held = flags.intersection([.command, .option, .control, .shift])
        var hidden: [NSMenuItem] = []
        var index = 0
        while index < items.count {
            var set = [items[index]]
            index += 1
            while index < items.count, items[index].isAlternate {
                set.append(items[index])
                index += 1
            }
            let shown = set.dropFirst().first { $0.keyEquivalentModifierMask == held } ?? set[0]
            hidden += set.filter { $0 !== shown }
        }
        return hidden
    }

    /// The size as it opens. `size` alone also counts the hidden alternates.
    /// They go back exactly where they were: an alternate only works right
    /// after its item.
    func openingSize(for flags: NSEvent.ModifierFlags) -> NSSize {
        let hidden = hiddenAlternates(for: flags).map { (item: $0, index: index(of: $0)) }
        hidden.forEach { removeItem($0.item) }
        let opening = size
        hidden.sorted { $0.index < $1.index }.forEach { insertItem($0.item, at: $0.index) }
        return opening
    }
}

// MARK: - Right-click host

extension View {
    /// Pops an AppKit menu on right-click (or Control-click). The overlay only
    /// takes mouse-down events of those two kinds, so taps, drags and hover
    /// pass through to the SwiftUI view underneath.
    /// The menu opens beside the tile on the side away from the screen edge
    /// (above it on the bottom dock), centered on it, like the native Dock.
    /// With a `hold`, the same menu can be opened by `menuHold(_:)` on the tile.
    /// With a `magnifyID`, the right-click area and the menu's anchor follow
    /// the magnified tile.
    func appKitContextMenu(edge: DockEdge = .bottom, hold: MenuHold? = nil, magnifyID: String? = nil,
                           _ menu: @escaping () -> NSMenu) -> some View {
        overlay(RightClickMenuHost(edge: edge, hold: hold, menu: menu).magnifiedHitArea(id: magnifyID))
    }

    /// Press-and-hold opens the same menu as right-click, like the native Dock.
    /// Simultaneous with the tap, not exclusive: an exclusive LongPress/Tap
    /// sequence can swallow short clicks in this non-activating hosting view.
    /// Moving more than 4pt fails the long press so reorder / drag-out wins.
    func menuHold(_ hold: MenuHold, onTap: @escaping () -> Void) -> some View {
        onTapGesture {
            if !hold.fired { onTap() }
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: MenuHold.delay, maximumDistance: MenuHold.maxDistance)
                .onChanged { _ in hold.fired = false }
                .onEnded { completed in
                    if completed { hold.fire() }
                }
        )
    }
}

/// Connects a tile's press-and-hold to its right-click menu host.
final class MenuHold {
    static let delay: TimeInterval = 0.5
    static let maxDistance: CGFloat = 4

    fileprivate var show: (() -> Void)?
    fileprivate var fired = false

    fileprivate func fire() {
        fired = true
        actionsLogger.info("press and hold: opening menu")
        show?()
    }
}

private struct RightClickMenuHost: NSViewRepresentable {
    let edge: DockEdge
    let hold: MenuHold?
    let menu: () -> NSMenu

    func makeNSView(context: Context) -> RightClickView {
        let view = RightClickView()
        update(view)
        return view
    }

    func updateNSView(_ view: RightClickView, context: Context) { update(view) }

    private func update(_ view: RightClickView) {
        view.menuProvider = menu
        view.edge = edge
        hold?.show = { [weak view] in view?.show() }
    }
}

private final class RightClickView: NSView {
    var menuProvider: (() -> NSMenu)?
    var edge: DockEdge = .bottom
    private static let gap: CGFloat = 4

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let wantsMenu = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        return wantsMenu ? super.hitTest(point) : nil
    }

    override func rightMouseDown(with event: NSEvent) { show() }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { show() } else { super.mouseDown(with: event) }
    }

    func show() {
        // Hold across Dock capture and popUp. Settings resigns key during
        // AXShowMenu; applying that mid-build would turn auto-hide back on
        // and slide the dock away. didEndTracking still clears menuIsOpen
        // (only NativeDockMenu.isCapturing is ignored there).
        MenuKeyFocus.shared.beginPresenting()
        defer { MenuKeyFocus.shared.endPresenting() }
        guard let menu = menuProvider?() else { return }
        // popUp puts the menu's top-left corner at the point. Screen
        // coordinates (y up) avoid any view flipping; AppKit nudges the menu
        // back on screen if needed.
        guard let window else { return }
        let tile = window.convertToScreen(convert(bounds, to: nil))
        let size = menu.openingSize(for: NSEvent.modifierFlags)
        let gap = Self.gap
        let origin: NSPoint
        switch edge {
        case .bottom: origin = NSPoint(x: tile.midX - size.width / 2, y: tile.maxY + gap + size.height)
        case .left: origin = NSPoint(x: tile.maxX + gap, y: tile.midY + size.height / 2)
        case .right: origin = NSPoint(x: tile.minX - gap - size.width, y: tile.midY + size.height / 2)
        }
        MenuKeyFocus.shared.popUp(menu, at: origin, from: window)
    }
}

/// Portside is never the active app, so keys pressed while one of its
/// menus is open went to the frontmost app: Escape did not close the menu
/// and the arrow keys did not move through it. While a menu tracks, a tiny
/// invisible non-activating panel takes key focus (the frontmost app stays
/// active, like the rename field in a group grid), so key events come to
/// Portside's menu tracking. Ordering it out afterwards gives keyboard focus
/// back to the frontmost app.
final class MenuKeyFocus {
    static let shared = MenuKeyFocus()

    /// True from menu build through `popUp` return. NativeDockMenu's brief
    /// Dock menu and any hide-timer races must not slide the dock away while
    /// this is set, or the tile menu never appears.
    private(set) var isPresenting = false
    /// DockEngine flushes deferred Settings key-focus changes here.
    var onPresentationEnded: (() -> Void)?

    /// Set by DockEngine. The background for the dock's menus, nil for the
    /// system one.
    var menuLook: (() -> DockLook?)?

    private let panel: KeyOnlyPanel

    private init() {
        panel = KeyOnlyPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = DockPanel.windowLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
    }

    /// Pops `menu` with its top-left corner at `origin` (screen points) and
    /// returns when it closes.
    ///
    /// Pass `from` when the click came from a window above `.popUpMenu` (the
    /// stack / group overlay). NSMenu windows sit at pop-up level, so a higher
    /// overlay would cover them; that window is demoted for the tracking run.
    func popUp(_ menu: NSMenu, at origin: NSPoint, from window: NSWindow? = nil) {
        // Borrow whenever Settings (or any other Portside window) is key.
        // Leaving Settings key dismisses the tile menu as soon as it opens.
        let borrow = !panel.isKeyWindow
        if borrow { reclaimKey(at: origin) }
        let priorLevel: NSWindow.Level?
        if let window, window.level.rawValue > NSWindow.Level.popUpMenu.rawValue {
            priorLevel = window.level
            window.level = .popUpMenu
        } else {
            priorLevel = nil
        }
        actionsLogger.info("menu opened (key focus borrowed: \(borrow), key: \(self.panel.isKeyWindow), active: \(NSApp.isActive))")
        let backdrop = menuLook?().map(DockMenuBackdrop.init)
        backdrop?.start()
        menu.popUp(positioning: nil, at: origin, in: nil)
        backdrop?.stop()
        if let window, let priorLevel { window.level = priorLevel }
        if borrow { panel.orderOut(nil) }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        actionsLogger.info("menu closed, frontmost app \(front, privacy: .public), portside active: \(NSApp.isActive)")
    }

    /// Take key focus for menu tracking; used while presenting so Settings
    /// cannot reclaim key and dismiss the menu.
    func reclaimKey(at origin: NSPoint? = nil) {
        if let origin {
            panel.setFrameOrigin(NSPoint(x: origin.x, y: origin.y - 1))
        }
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    fileprivate func beginPresenting() { isPresenting = true }
    fileprivate func endPresenting() {
        isPresenting = false
        onPresentationEnded?()
    }
}

private final class KeyOnlyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
