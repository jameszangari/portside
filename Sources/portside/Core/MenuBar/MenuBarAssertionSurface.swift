import AppKit
import ApplicationServices
import notify
import OSLog

/// Which bundles to hide and what the allow-list holds. Pure.
enum MenuBarAssertionPlan {
    /// Codes 0 to 8 follow Bartender 7.3's macOS 27 list (battery, bluetooth,
    /// clock, displays, keyboard, volume, wifi, screen mirroring, Control
    /// Center). 0, 1, 2, 5, 6 and 8 were verified by hand on macOS 27.0.1;
    /// 3, 4 and 7 only change anything while that item is on the bar.
    /// Now Playing has no code, so no app can hide it this way.
    static let systemItems = Array(0...8)
    /// Apple's own items, by the section-map bundle name Layout gives them.
    static let appleItems: [(bundle: String, code: Int, title: String, symbol: String)] = [
        ("apple.battery", 0, "Battery", "battery.100"),
        ("apple.bluetooth", 1, "Bluetooth", "wave.3.right"),
        ("apple.clock", 2, "Clock", "clock"),
        ("apple.display", 3, "Display", "display"),
        ("apple.keyboard", 4, "Keyboard Brightness", "light.max"),
        ("apple.sound", 5, "Sound", "speaker.wave.2"),
        ("apple.wifi", 6, "Wi-Fi", "wifi"),
        ("apple.screenmirroring", 7, "Screen Mirroring", "rectangle.on.rectangle"),
        ("apple.controlcenter", 8, "Control Center", "switch.2"),
    ]
    /// Menu bar managers that hide items themselves. Two holders union their
    /// allow-lists, so neither would hide what it means to.
    static let otherManagers: Set<String> = ["com.stonerl.thaw", "com.jordanbaird.ice", "com.surteesstudios.bartender", "com.dwarvesv.minimalbar"]

    static func conflictingManager(running: [String]) -> String? {
        running.first { otherManagers.contains($0.lowercased()) }
    }

    /// macOS 27 only treats a status item as the app's own when the app is in
    /// /Applications. From anywhere else any hide also takes Portside's icon.
    static func locationProblem(bundlePath: String) -> String? {
        bundlePath.hasPrefix("/Applications/") ? nil
            : "macOS only keeps Portside's own icon while hiding when Portside is in /Applications. Install it there to hide items."
    }

    /// You put Portside's own icon in a hidden section, so it hides with the
    /// rest and a missing icon is the point, not a failure.
    static func hidesPortside(hidden: Set<String>, portside: String) -> Bool {
        hidden.contains(portside.lowercased())
    }

    /// Owners that must stay allowed: Apple's own extras and SystemUIServer.
    static let alwaysAllowed = ["com.apple.MenuBarAgent", "com.apple.systemuiserver"]

    /// Bundles whose every assigned item is in `sections`. macOS hides by app,
    /// so an app with one item left Visible stays visible. Apple's own and
    /// unidentified owners are never hidden.
    static func hiddenBundles(assignments: [String: MenuBarSection], sections: Set<MenuBarSection>) -> Set<String> {
        var byBundle: [String: [MenuBarSection]] = [:]
        for (id, section) in assignments {
            guard let bundle = id.split(separator: ":", maxSplits: 1).first.map({ String($0).lowercased() }),
                  !bundle.hasPrefix("pid"), !bundle.hasPrefix("com.apple.") else { continue }
            byBundle[bundle, default: []].append(section)
        }
        return Set(byBundle.filter { $0.value.allSatisfy(sections.contains) }.keys)
    }

    /// Every running bundle that is not hidden, plus Apple's owners and
    /// Portside itself unless you hid it too, in a fixed order so equal
    /// inputs compare equal.
    static func config(running: [String], hidden: Set<String>, portside: String) -> MenuBarAssertionConfig {
        var allowed = Set(running.filter { !hidden.contains($0.lowercased()) })
        allowed.formUnion(alwaysAllowed)
        if hidesPortside(hidden: hidden, portside: portside) {
            allowed.remove(portside)
        } else {
            allowed.insert(portside)
        }
        let codes = appleItems.filter { !hidden.contains($0.bundle) }.map(\.code)
        return MenuBarAssertionConfig(systemItems: codes, bundleIdentifiers: allowed.sorted())
    }
}

/// Holds the assertion and moves it toward the latest intent. An assertion
/// cannot be updated in place, so a change replaces it. While hiding, the old
/// one is released only after the new one is confirmed: live assertions union
/// their allow-lists, so nothing hidden flashes back during the swap. A request
/// that arrives while an activation is pending is held and the latest one wins
/// when it lands. Reveal is immediate and cancels everything.
@MainActor
final class MenuBarAssertionController {
    private let bridge: MenuBarAssertionBridge
    private let activationTimeout: Duration
    private let verifyDelay: Duration
    /// Nil when Portside's own icon is confirmed drawn, else why not.
    private let verifyControl: @MainActor () async -> String?
    private var handle: MenuBarAssertionHandle?
    /// The confirmed assertion a pending replacement will take over from.
    private var outgoing: MenuBarAssertionHandle?
    /// What the live or pending assertion carries.
    private(set) var applied: MenuBarAssertionConfig?
    /// The latest intent. Nil means revealed.
    private var wanted: MenuBarAssertionConfig?
    private(set) var isActivating = false
    private var generation = 0
    private var timer: Task<Void, Never>?
    private let log = Logger(subsystem: "com.james.portside", category: "menubar-assertion")
    /// Called after the assertion has been released because hiding failed.
    var onFailure: (@MainActor (String) -> Void)?

    init(
        bridge: MenuBarAssertionBridge,
        activationTimeout: Duration = .seconds(3),
        verifyDelay: Duration = .milliseconds(1500),
        verifyControl: @escaping @MainActor () async -> String?
    ) {
        self.bridge = bridge
        self.activationTimeout = activationTimeout
        self.verifyDelay = verifyDelay
        self.verifyControl = verifyControl
    }

    var isHolding: Bool { handle != nil }

    /// Nil reveals. `force` replaces even an identical assertion, for a
    /// restarted MenuBarAgent that may have dropped it.
    func request(_ config: MenuBarAssertionConfig?, force: Bool = false) {
        wanted = config
        guard let config else {
            release()
            return
        }
        if isActivating { return }
        if !force, applied == config, handle != nil { return }
        start(config)
    }

    /// Releases at once, even while an activation is pending.
    func release() {
        wanted = nil
        generation += 1
        isActivating = false
        timer?.cancel()
        timer = nil
        applied = nil
        let old = handle
        handle = nil
        old?.invalidate()
        let previous = outgoing
        outgoing = nil
        previous?.invalidate()
    }

    private func start(_ config: MenuBarAssertionConfig) {
        if let reason = bridge.unavailableReason {
            fail(reason)
            return
        }
        // Keep the confirmed one until this one lands.
        if let current = handle {
            outgoing?.invalidate()
            outgoing = current
            handle = nil
        }
        generation += 1
        let mine = generation
        isActivating = true
        applied = config
        guard let started = bridge.activate(config, completion: { [weak self] error in self?.completed(mine, error: error) }) else {
            fail("The menu bar assertion could not be created.")
            return
        }
        handle = started
        timer?.cancel()
        timer = Task { [weak self, activationTimeout] in
            try? await Task.sleep(for: activationTimeout)
            guard !Task.isCancelled else { return }
            self?.timedOut(mine)
        }
    }

    private func completed(_ mine: Int, error: String?) {
        guard mine == generation, isActivating else { return }
        isActivating = false
        timer?.cancel()
        timer = nil
        if let error {
            fail("macOS refused the hide: \(error)")
            return
        }
        let previous = outgoing
        outgoing = nil
        previous?.invalidate()
        if let wanted, wanted != applied {
            start(wanted)
            return
        }
        scheduleVerify(mine)
    }

    private func timedOut(_ mine: Int) {
        guard mine == generation, isActivating else { return }
        fail("macOS did not answer the hide request.")
    }

    /// After the bar has settled, confirms Portside's own icon is still drawn.
    /// A miss gets one more look half a delay later, so a bar caught mid-change
    /// does not undo a good hide.
    private func scheduleVerify(_ mine: Int) {
        timer?.cancel()
        timer = Task { [weak self, verifyDelay] in
            try? await Task.sleep(for: verifyDelay)
            guard !Task.isCancelled, let self, self.stillCurrent(mine) else { return }
            let first = await self.verifyControl()
            guard !Task.isCancelled, self.stillCurrent(mine), first != nil else { return }
            try? await Task.sleep(for: verifyDelay / 2)
            guard !Task.isCancelled, self.stillCurrent(mine) else { return }
            let second = await self.verifyControl()
            guard !Task.isCancelled, self.stillCurrent(mine) else { return }
            if let reason = second { self.fail(reason) }
        }
    }

    /// Runs the own-icon check again on the live assertion.
    func reverify() {
        guard handle != nil, !isActivating else { return }
        scheduleVerify(generation)
    }

    private func stillCurrent(_ mine: Int) -> Bool { mine == generation && handle != nil && !isActivating }

    private func fail(_ reason: String) {
        log.error("hide failed: \(reason, privacy: .public)")
        release()
        onFailure?(reason)
    }
}

/// The assertion-backed surface (macOS 27). The control item and dividers are
/// the existing status items; dividers only mark where sections begin. Hiding
/// means holding an assertion that allows every running app except those
/// assigned to Hidden. Membership is read from the saved layout assignments.
@MainActor
final class AssertionShelfSurface: MenuBarShelfSurface {
    /// How long a brand-new app gets to put its icon on the bar.
    nonisolated static let newIconWait: Duration = .milliseconds(2500)

    private let base: MenuBarShelfSurface
    private let controller: MenuBarAssertionController
    private let assignments: () -> [String: MenuBarSection]
    private let assign: (String, MenuBarSection) -> Void
    var moveLegacyItem: (String, MenuBarSection) -> Void = { _, _ in }
    private let newItemsSection: () -> MenuBarSection
    private let runningBundles: () -> [String]
    private let drawnOwners: () async -> Set<pid_t>?
    private let overflowAllowed: () -> Bool
    private let presentation: () -> MenuBarPresentation
    private let barLocation: () -> MenuBarBarLocation
    private let barLook: () -> MenuBarOverflowPanel.Look
    private let emptyClickToggles: () -> Bool
    private let dismissBar: () -> Void
    private let itemSnapshot: () async -> MenuBarSnapshot
    /// A new sweep. The open bar updates in place if it found anything else.
    private let freshSnapshot: (() async -> MenuBarSnapshot)?
    /// Opened by a shortcut, so the bar takes the arrow keys.
    var opensWithKeyboard: @MainActor () -> Bool = { false }
    /// Icons were dragged into a new order in the bar: the apps of one row.
    var saveBarOrder: @MainActor ([String], UUID?) -> Void = { _, _ in }
    var openArrangeSettings: @MainActor () -> Void = {}
    private let warmItems: () -> Void
    private let itemsChanged: () -> Void
    /// Menus of the open bar's items, read as it opens so a click shows at once.
    private var menuReads: [String: Task<[MenuBarMirrorRow], Never>] = [:]
    private let portsideBundle: String
    private let bundlePath: String
    private let launchDebounce: Duration
    private var hidden = false
    /// Set while the held assertion hides Portside's own icon on purpose.
    private final class Flag { var on = false }
    private let ownIconHidden: Flag
    private var installed = false
    private var alwaysHiddenClipped = false
    private var observers: [NSObjectProtocol] = []
    private var launchTask: Task<Void, Never>?
    private var hookTokens: [Int32] = []
    private let onToggle: () -> Void
    private let turnOff: () -> Void
    private let developerHooks: Bool
    private var explainedLocation = false
    /// The shelf reads as open while its items stay hidden and show in the bar.
    private var barOpen = false
    private var failingOpen = false
    private let panel = MenuBarOverflowPanel()
    private var panelTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var groupItems: [UUID: NSStatusItem] = [:]
    private var groupTargets: [UUID: GroupIconTarget] = [:]
    private let store: MenuBarArrangementStore
    private let method: () -> MenuBarHidingMethod
    private let nativeHider: MenuBarNativeHider?
    private let watchInterval: Duration
    var failureHandler: (@MainActor (String) -> Void)?

    let hidesByMembership: Bool
    private(set) var legacyAssignments: [String: MenuBarSection] = [:]
    private var legacyHideTask: Task<Void, Never>?
    private let legacySlots: () async -> [MenuBarSlot]?
    var hasHiddenAssignments: Bool {
        // Only the assertion needs /Applications; Native edits Control
        // Center's list and hides from anywhere (see `refresh`).
        let native = method() == .native && nativeHider?.isAvailable == true
        return (native || MenuBarAssertionPlan.locationProblem(bundlePath: bundlePath) == nil)
            && !MenuBarAssertionPlan.hiddenBundles(assignments: assignments(), sections: [.hidden, .alwaysHidden]).isEmpty
    }

    /// A display or wake event: look again that Portside's icon survived.
    func revalidate() { controller.reverify() }

    func membershipDidChange() { refresh() }

    init(
        base: MenuBarShelfSurface,
        bridge: MenuBarAssertionBridge,
        hidesByMembership: Bool = true,
        legacySlots: @escaping () async -> [MenuBarSlot]? = { await Task.detached(priority: .userInitiated) { AXMenuBarMover.live.slots() }.value },
        assignments: @escaping () -> [String: MenuBarSection],
        assign: @escaping (String, MenuBarSection) -> Void = { _, _ in },
        newItemsSection: @escaping () -> MenuBarSection = { .visible },
        runningBundles: @escaping () -> [String] = { NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier) },
        portsideBundle: String = Bundle.main.bundleIdentifier ?? "com.james.portside",
        bundlePath: String = Bundle.main.bundlePath,
        drawnOwners: @escaping () async -> Set<pid_t>? = { await MenuBarDrawnOwners.read() },
        accessibilityTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
        overflowAllowed: @escaping () -> Bool = { false },
        presentation: @escaping () -> MenuBarPresentation = { .menuBar },
        barLocation: @escaping () -> MenuBarBarLocation = { .dynamic },
        barLook: @escaping () -> MenuBarOverflowPanel.Look = { MenuBarOverflowPanel.Look() },
        emptyClickToggles: @escaping () -> Bool = { false },
        dismissBar: @escaping () -> Void = {},
        itemSnapshot: @escaping () async -> MenuBarSnapshot = { await MenuBarSnapshotCache.live.latest() },
        freshSnapshot: (() async -> MenuBarSnapshot)? = nil,
        warmItems: @escaping () -> Void = {},
        itemsChanged: @escaping () -> Void = {},
        store: MenuBarArrangementStore = MenuBarArrangementStore(defaults: .standard),
        method: @escaping () -> MenuBarHidingMethod = { .standard },
        nativeHider: MenuBarNativeHider? = nil,
        watchInterval: Duration = .seconds(5),
        launchDebounce: Duration = .milliseconds(400),
        activationTimeout: Duration = .seconds(3),
        verifyDelay: Duration = .milliseconds(1500),
        developerHooks: Bool = false,
        onToggle: @escaping () -> Void = {},
        turnOff: @escaping () -> Void = {}
    ) {
        self.base = base
        self.hidesByMembership = hidesByMembership
        self.legacySlots = legacySlots
        self.assignments = assignments
        self.assign = assign
        self.newItemsSection = newItemsSection
        self.runningBundles = runningBundles
        self.drawnOwners = drawnOwners
        self.overflowAllowed = overflowAllowed
        self.presentation = presentation
        self.barLocation = barLocation
        self.barLook = barLook
        self.emptyClickToggles = emptyClickToggles
        self.dismissBar = dismissBar
        self.itemSnapshot = itemSnapshot
        self.freshSnapshot = freshSnapshot
        self.warmItems = warmItems
        self.itemsChanged = itemsChanged
        self.store = store
        self.method = method
        self.nativeHider = nativeHider
        self.watchInterval = watchInterval
        self.portsideBundle = portsideBundle
        self.bundlePath = bundlePath
        self.launchDebounce = launchDebounce
        self.developerHooks = developerHooks
        self.onToggle = onToggle
        self.turnOff = turnOff
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownIcon = Flag()
        ownIconHidden = ownIcon
        controller = MenuBarAssertionController(
            bridge: bridge,
            activationTimeout: activationTimeout,
            verifyDelay: verifyDelay,
            verifyControl: { [base] in
                if ownIcon.on { return nil }
                guard base.controlIsOnScreen() else { return "Portside's control item is not on screen, so the hide was undone." }
                // The status item window keeps its frame while hidden, so ask the
                // menu bar itself whether Portside still has an item drawn.
                guard let drawn = await drawnOwners() else {
                    // Trusted but unreadable means the bar is not on screen
                    // right now (locked, full screen), not that the icon is gone.
                    return accessibilityTrusted() ? nil : "Portside could not confirm its own menu bar icon because Accessibility is off, so the hide was undone."
                }
                return drawn.contains(ownPID) || (base as? StatusItemShelfSurface)?.icon == .off ? nil : "macOS hid Portside's own menu bar icon along with the others, so the hide was undone. Install Portside in /Applications."
            }
        )
        controller.onFailure = { [weak self] reason in
            self?.noteDiagnostic(lastFailure: reason)
            // After the current call returns, so the shelf can take its state
            // back without running inside its own `hide`.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.failureHandler?(reason) } }
        }
    }

    func install() {
        guard !installed else { return }
        installed = true
        base.install()
        nativeHider?.recover()
        if hidesByMembership { startWatching() }
        syncGroupIcons()
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundle = app?.bundleIdentifier
            let pid = app?.livePID
            MainActor.assumeIsolated {
                self?.itemsChanged()
                self?.appLaunched(bundle: bundle, pid: pid)
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.itemsChanged() }
        })
        warmItems()
        if developerHooks {
            installHooks()
            noteDiagnostic(lastFailure: nil)
        }
    }

    func noteFailOpen() {
        failingOpen = true
        legacyHideTask?.cancel()
        closePanel()
    }

    func applyLook(_ look: MenuBarLook) { base.applyLook(look) }

    func apply(hidden: Bool) {
        let wasHidden = self.hidden
        defer { failingOpen = false }
        let bar = !failingOpen && usesBar()
        let control = base as? StatusItemShelfSurface
        control?.hidesDivider = bar || control?.icon == .off
        if !hidden, wasHidden, bar {
            barOpen = true
            if hidesByMembership { base.apply(hidden: false) }
            base.setControlHidden(false)
            openBar()
            return
        }
        legacyHideTask?.cancel()
        barOpen = false
        self.hidden = hidden
        base.setControlHidden(hidden)
        if hidden, !hidesByMembership {
            let bars = base.barFrames()
            legacyHideTask = Task { [weak self, legacySlots] in
                let slots = await legacySlots()
                guard !Task.isCancelled, let self, self.installed, self.hidden else { return }
                if let bars, slots != nil {
                    self.legacyAssignments = self.assignments()
                    for slot in slots ?? [] {
                        if let section = MenuBarLayoutPlanner.section(of: slot, bars: bars) {
                            self.legacyAssignments[slot.id] = section
                        }
                    }
                }
                self.base.apply(hidden: true)
                self.base.setControlHidden(!self.barOpen)
            }
        } else {
            base.apply(hidden: hidden)
        }
        refresh()
        if hidden {
            closePanel()
            if bar { warmItems() }
        } else if wasHidden {
            offerPanelIfCrowded()
        }
    }

    func controlIsOnScreen() -> Bool { base.controlIsOnScreen() }

    func remove() {
        installed = false
        legacyHideTask?.cancel()
        launchTask?.cancel()
        launchTask = nil
        watchTask?.cancel()
        watchTask = nil
        closePanel()
        barOpen = false
        removeGroupIcons()
        controller.release()
        nativeHider?.setHidden([])
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
        observers = []
        removeHooks()
        base.remove()
    }

    func installAlwaysHidden() { base.installAlwaysHidden() }

    func applyAlwaysHidden(hidden: Bool) {
        alwaysHiddenClipped = hidden
        base.applyAlwaysHidden(hidden: hidden)
        refresh()
        if barOpen { openBar() }
    }

    func removeAlwaysHidden() {
        alwaysHiddenClipped = false
        base.removeAlwaysHidden()
        refresh()
    }

    func barFrames() -> MenuBarBars? { base.barFrames() }

    /// Releases when nothing should be hidden. Otherwise asks for the
    /// allow-list that hides the assigned apps; no assignment, no hide.
    private func refresh(force: Bool = false) {
        guard installed, hidesByMembership else { return }
        let sections: Set<MenuBarSection> = hidden ? [.hidden, .alwaysHidden] : (alwaysHiddenClipped ? [.alwaysHidden] : [])
        if method() == .native, let nativeHider, nativeHider.isAvailable {
            controller.release()
            let bundles = MenuBarAssertionPlan.hiddenBundles(assignments: assignments(), sections: sections)
                .filter { !$0.hasPrefix("apple.") }
            if nativeHider.setHidden(bundles) != nil { return }
        }
        nativeHider?.recover()
        guard !sections.isEmpty else {
            controller.request(nil)
            return
        }
        if let problem = MenuBarAssertionPlan.locationProblem(bundlePath: bundlePath) {
            controller.release()
            if hidden {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        self?.failureHandler?(problem)
                        self?.explainLocationOnce(problem)
                    }
                }
            }
            return
        }
        let running = runningBundles()
        if let other = MenuBarAssertionPlan.conflictingManager(running: running) {
            controller.release()
            let reason = "Another menu bar manager is running (\(other)). Quit it to hide items with Portside."
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.failureHandler?(reason) } }
            return
        }
        let hiddenBundles = MenuBarAssertionPlan.hiddenBundles(assignments: assignments(), sections: sections)
        guard !running.isEmpty, !hiddenBundles.isEmpty else {
            controller.release()
            if hidden {
                let reason = "No app is assigned to Hidden, so there is nothing to hide."
                DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.failureHandler?(reason) } }
            }
            return
        }
        ownIconHidden.on = MenuBarAssertionPlan.hidesPortside(hidden: hiddenBundles, portside: portsideBundle)
        controller.request(MenuBarAssertionPlan.config(running: running, hidden: hiddenBundles, portside: portsideBundle), force: force)
    }

    /// Reached only from an explicit hide, so the eye never just does nothing.
    private func explainLocationOnce(_ problem: String) {
        // Not under XCTest: the alert would wait for a click forever.
        guard !explainedLocation, NSApp?.isRunning == true else { return }
        explainedLocation = true
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Portside can't hide items from here"
        alert.informativeText = problem
        alert.runModal()
    }

    /// A new app is not on the allow-list, so its icon would be hidden. Look
    /// again shortly after it launches.
    private func appLaunched(bundle: String?, pid: pid_t?) {
        if bundle == "com.apple.MenuBarAgent" {
            refresh(force: true)
            return
        }
        guard hidden || alwaysHiddenClipped else { return }
        launchTask?.cancel()
        launchTask = Task { [weak self, launchDebounce] in
            try? await Task.sleep(for: launchDebounce)
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    // MARK: New items

    /// An icon can appear long after its app launched, so the bar itself is
    /// watched. An owner never seen before goes to the New Items section.
    private func startWatching() {
        watchTask = Task { [weak self, watchInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: watchInterval)
                guard !Task.isCancelled, let self else { return }
                await self.watchTick()
            }
        }
    }

    private func watchTick() async {
        guard let pids = await drawnOwners() else { return }
        let bundles = Set(pids.compactMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier?.lowercased() })
        let saved = Set(assignments().keys.map(MenuBarLayoutService.bundle(of:)))
        let change = MenuBarNewItems.arrivals(drawn: bundles, known: store.knownOwners, saved: saved, portside: portsideBundle.lowercased())
        guard store.knownOwners != change.known else { return }
        store.knownOwners = change.known
        let section = newItemsSection()
        guard section != .visible, !change.arrivals.isEmpty else { return }
        for bundle in change.arrivals { assign(bundle, section) }
        refresh()
    }

    // MARK: Portside Bar

    /// macOS draws its own "more items" chevron when the bar is full. Some of
    /// the items just revealed are then out of reach, so offer them here.
    private func offerPanelIfCrowded() {
        guard overflowAllowed() else { return }
        panelTask?.cancel()
        panelTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, !self.hidden else { return }
            guard await MenuBarDrawnOwners.barIsOverflowing() else { return }
            let sections: Set<MenuBarSection> = self.alwaysHiddenClipped ? [.hidden] : [.hidden, .alwaysHidden]
            await self.showPanel(only: nil, sections: sections, anchor: (self.base as? StatusItemShelfSurface)?.controlFrame)
        }
    }

    var controlFrame: NSRect? { (base as? StatusItemShelfSurface)?.controlFrame }
    func moveControlToLeftEnd() { (base as? StatusItemShelfSurface)?.moveControlToLeftEnd() }

    private func usesBar() -> Bool {
        switch presentation() {
        case .menuBar: return false
        case .portsideBar: return true
        case .portsideBarOnNotch:
            let screen = DockScreen.screen(containing: NSEvent.mouseLocation)
            return (screen?.safeAreaInsets.top ?? 0) > 0
        }
    }

    /// Opens the bar for the Hidden section. If it has nothing to list, which
    /// includes Accessibility being off, the items really are revealed.
    private func openBar() {
        let sections: Set<MenuBarSection> = alwaysHiddenClipped ? [.hidden] : [.hidden, .alwaysHidden]
        let anchor = (base as? StatusItemShelfSurface)?.controlFrame
        let pointer = NSEvent.mouseLocation
        let location = barLocation()
        let probe = LiveMenuBarEmptyAreaProbe()
        let placement = MenuBarBarPlacement(location: location, pointer: pointer, pointerOnEmptyBar: location == .dynamic && probe.isClickableBar(pointer))
        panelTask?.cancel()
        let pendingHide = legacyHideTask
        panelTask = Task { [weak self] in
            await pendingHide?.value
            guard !Task.isCancelled, let self, self.barOpen else { return }
            let shown = await self.showPanel(only: nil, sections: sections, anchor: anchor, placement: placement, bar: true)
            guard !Task.isCancelled, self.barOpen, !shown else { return }
            self.barOpen = false
            self.hidden = false
            if !self.hidesByMembership { self.base.apply(hidden: false) }
            self.refresh()
        }
    }

    private func barDismissed() {
        guard barOpen else { return }
        dismissBar()
    }

    /// A click that will toggle the shelf anyway must not also dismiss the bar,
    /// or the toggle would open it again.
    private func clickWillToggle(_ point: NSPoint) -> Bool {
        if let frame = (base as? StatusItemShelfSurface)?.controlFrame, frame.contains(point) { return true }
        return emptyClickToggles() && LiveMenuBarEmptyAreaProbe().isClickableBar(point)
    }

    /// Rows per named group, then the rest, in the saved order. Items never
    /// come from a section that is meant to stay out.
    private func barRows(only group: UUID?, sections: Set<MenuBarSection>, snapshot: MenuBarSnapshot) -> [MenuBarOverflowPanel.Row] {
        let selected = hidesByMembership ? assignments() : assignments().merging(legacyAssignments) { _, actual in actual }
        var eligible = hidesByMembership
            ? MenuBarAssertionPlan.hiddenBundles(assignments: selected, sections: sections)
            : Set(selected.filter { sections.contains($0.value) }.keys.map(MenuBarLayoutService.bundle(of:)))
        var byBundle: [String: [MenuBarOverflowPanel.Entry]] = [:]
        for item in snapshot.items {
            // The sweep can be older than the last quit.
            guard let bundle = item.ownerBundleID?.lowercased(), NSRunningApplication(processIdentifier: item.pid) != nil else { continue }
            if !hidesByMembership, !sections.contains(selected[item.id] ?? .visible) { continue }
            let entry = MenuBarOverflowPanel.Entry(
                item: item, bundle: bundle, icon: item.menuBarIcon,
                menuBarOnly: store.opensOnlyFromMenuBar(bundle)
            )
            byBundle[bundle, default: []].append(entry)
        }
        if !hidesByMembership, sections.contains(.visible) { eligible.formUnion(byBundle.keys) }
        let saved = store.order
        let order = [MenuBarSection.alwaysHidden, .hidden, .visible].flatMap { saved[$0] ?? [] }
        return MenuBarBarPlan.rows(groups: store.groups, only: group, eligible: eligible, byBundle: byBundle, order: order)
    }

    /// False when there was nothing to show.
    @discardableResult
    private func showPanel(only group: UUID?, sections: Set<MenuBarSection>, anchor: NSRect?, placement: MenuBarBarPlacement = MenuBarBarPlacement(), bar: Bool = false) async -> Bool {
        let snapshot = await itemSnapshot()
        guard !Task.isCancelled else { return false }
        var rows = barRows(only: group, sections: sections, snapshot: snapshot)
        if rows.isEmpty, let freshSnapshot {
            rows = barRows(only: group, sections: sections, snapshot: await freshSnapshot())
            guard !Task.isCancelled else { return false }
        }
        guard !rows.isEmpty else { return false }
        shownRows = { [weak self] snapshot in self?.barRows(only: group, sections: sections, snapshot: snapshot) ?? [] }
        // A double-click adds Always Hidden to the bar the first click opened.
        if bar, panel.isShown, showsBar {
            panel.update(rows)
            prepareMenus(rows)
            return true
        }
        showsBar = bar
        cancelMenuReads()
        let reorder: @MainActor ([String], UUID?) -> Void = { [weak self] bundles, group in self?.saveBarOrder(bundles, group) }
        let ignores: @MainActor (NSPoint) -> Bool = { [weak self] point in bar && (self?.clickWillToggle(point) ?? false) }
        let dismissed: @MainActor () -> Void = { [weak self] in if bar { self?.barDismissed() } }
        panel.show(
            rows, at: placement, look: barLook(), below: anchor, takesKeyboard: bar && opensWithKeyboard(),
            ignoresOutsideClick: ignores, onDismiss: dismissed,
            onReorder: hidesByMembership ? reorder : nil,
            onSecondary: { [weak self] entry, view in self?.showItemOptions(entry, from: view) },
            onOpen: { [weak self] entry, view in self?.open(entry, from: view) }
        )
        prepareMenus(rows)
        if let freshSnapshot {
            refreshTask = Task { [weak self] in
                let fresh = await freshSnapshot()
                guard !Task.isCancelled else { return }
                self?.updatePanel(fresh)
            }
        }
        return true
    }

    /// The open bar's rows for a snapshot, so it can change without reopening.
    private var shownRows: ((MenuBarSnapshot) -> [MenuBarOverflowPanel.Row])?
    private var refreshTask: Task<Void, Never>?
    /// The panel is the bar, not one group.
    private var showsBar = false

    private func updatePanel(_ snapshot: MenuBarSnapshot) {
        guard panel.isShown, let rows = shownRows?(snapshot) else { return }
        if rows.isEmpty {
            panel.dismiss()
        } else {
            panel.update(rows)
            prepareMenus(rows)
        }
    }

    private func prepareMenus(_ rows: [MenuBarOverflowPanel.Row]) {
        for entry in rows.flatMap(\.entries) where !entry.menuBarOnly { _ = menuRead(entry.item) }
    }

    private func closePanel() {
        panelTask?.cancel()
        panelTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        shownRows = nil
        panel.close()
        cancelMenuReads()
    }

    private func menuRead(_ item: MenuBarItem) -> Task<[MenuBarMirrorRow], Never> {
        if let read = menuReads[item.id] { return read }
        let read = Task { await MenuBarMenuReader.read(item) }
        menuReads[item.id] = read
        return read
    }

    private func cancelMenuReads() {
        for read in menuReads.values { read.cancel() }
        menuReads = [:]
    }

    /// Opens an item from the bar without touching the real menu bar: its menu
    /// is read and shown as Portside's own, or its window is opened and moved
    /// under the icon. Nothing is revealed and the pointer stays put.
    private func open(_ entry: MenuBarOverflowPanel.Entry, from view: NSView) {
        guard !store.opensOnlyFromMenuBar(entry.bundle) else { return }
        let item = entry.item
        let read = menuRead(item)
        panel.setOpening(entry.id)
        Task { [weak self] in
            let rows = await read.value
            guard let self, self.panel.isShown else { return }
            defer { self.panel.setOpening(nil) }
            if rows.isEmpty {
                await self.openWindow(entry, from: view)
            } else {
                // A choice was made, so the bar is done, like a menu bar menu.
                if self.panel.popUp(MenuBarMirrorMenu.make(rows), from: view) {
                    self.panel.dismiss()
                    return
                }
                // A row may have changed the menu, so read it again for the next click.
                guard self.panel.isShown, self.menuReads[item.id] == read else { return }
                self.menuReads[item.id] = nil
                _ = self.menuRead(item)
            }
        }
    }

    private func openWindow(_ entry: MenuBarOverflowPanel.Entry, from view: NSView) async {
        guard let window = view.window, let primary = NSScreen.screens.first, let screen = window.screen else { return }
        let icon = window.convertToScreen(view.convert(view.bounds, to: nil))
        let placement = MenuBarWindowPlacement(iconMidX: icon.midX, top: primary.frame.maxY - window.frame.minY + 6, minX: screen.visibleFrame.minX, maxX: screen.visibleFrame.maxX)
        let item = entry.item
        let outcome = await Task.detached(priority: .userInitiated) { MenuBarWindowOpener.open(item, placement: placement) }.value
        switch outcome {
        case .opened, .unavailable:
            return
        case .stuck:
            // A selection left behind keeps the bar from auto-hiding until this restarts.
            if hidesByMembership { MenuBarSystemProcess.killall("MenuBarAgent") }
        case .noEffect:
            break
        }
        store.markMenuBarOnly(entry.bundle)
        panel.markMenuBarOnly(entry.bundle)
    }

    /// Right-click on an icon. Accessibility has only the item's default press,
    /// so this is Portside's own menu.
    private func showItemOptions(_ entry: MenuBarOverflowPanel.Entry, from view: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let app = NSRunningApplication(processIdentifier: entry.item.pid)
        menu.addItem(MenuBarMirrorMenu.item("Open \(entry.item.ownerName)", enabled: app?.bundleURL != nil) { [weak self] in
            guard let url = app?.bundleURL else { return }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            MainActor.assumeIsolated { self?.panel.dismiss() }
        })
        menu.addItem(.separator())
        let current = assignments().first { MenuBarLayoutService.bundle(of: $0.key) == entry.bundle }?.value ?? .visible
        for section in MenuBarSection.allCases {
            let item = MenuBarMirrorMenu.item("Move to \(section.title)") { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard self.hidesByMembership else {
                        self.moveLegacyItem(entry.item.id, section)
                        self.panel.dismiss()
                        return
                    }
                    self.assign(entry.bundle, section)
                    self.refresh()
                    // The bar stays, so several icons can be sorted in a row.
                    Task { [weak self] in
                        guard let self else { return }
                        self.updatePanel(await self.itemSnapshot())
                    }
                }
            }
            item.state = section == current ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(MenuBarMirrorMenu.item("Arrange Icons…") { [weak self] in
            MainActor.assumeIsolated {
                self?.panel.dismiss()
                self?.openArrangeSettings()
            }
        })
        menu.addItem(MenuBarMirrorMenu.item("Quit \(entry.item.ownerName)", enabled: app != nil && !entry.item.isSystemHost) { [weak self] in
            app?.terminate()
            MainActor.assumeIsolated { self?.panel.dismiss() }
        })
        panel.popUp(menu, from: view)
    }

    // MARK: Group icons

    func groupsDidChange() { syncGroupIcons() }

    private func syncGroupIcons() {
        let wanted = store.groups.filter(\.showsIcon)
        for (id, item) in groupItems where !wanted.contains(where: { $0.id == id }) {
            NSStatusBar.system.removeStatusItem(item)
            groupItems[id] = nil
            groupTargets[id] = nil
        }
        for group in wanted {
            let item = groupItems[group.id] ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = "PortsideGroup-\(group.id.uuidString)"
            item.behavior = []
            item.button?.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: group.name)
            item.button?.toolTip = group.name
            let target = groupTargets[group.id] ?? GroupIconTarget { [weak self, id = group.id] in self?.openGroup(id) }
            groupTargets[group.id] = target
            item.button?.target = target
            item.button?.action = #selector(GroupIconTarget.clicked)
            groupItems[group.id] = item
        }
    }

    private func removeGroupIcons() {
        for item in groupItems.values { NSStatusBar.system.removeStatusItem(item) }
        groupItems = [:]
        groupTargets = [:]
    }

    private func openGroup(_ id: UUID) {
        if panel.isShown {
            panel.close()
            return
        }
        let anchor = groupItems[id]?.button?.window?.frame
        panelTask?.cancel()
        panelTask = Task { [weak self] in await self?.showPanel(only: id, sections: [.visible, .hidden, .alwaysHidden], anchor: anchor) }
    }

    // MARK: Developer hooks

    nonisolated static let diagnosticsPath = "/tmp/portside-assertion-diag.json"
    private var lastFailure: String?

    /// Only with the developer hooks on: where this copy runs from, whether it
    /// is Accessibility trusted, and the last reason a hide was undone, so a
    /// terminal can tell a hidden icon from an unverifiable one.
    private func noteDiagnostic(lastFailure failure: String?) {
        guard developerHooks else { return }
        if let failure { lastFailure = failure }
        let info: [String: Any] = [
            "pid": ProcessInfo.processInfo.processIdentifier,
            "bundlePath": Bundle.main.bundlePath,
            "executablePath": Bundle.main.executablePath ?? "",
            "bundleIdentifier": Bundle.main.bundleIdentifier ?? "",
            "accessibilityTrusted": AXIsProcessTrusted(),
            "lastFailure": lastFailure ?? NSNull(),
            "updated": Date().timeIntervalSince1970,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: Self.diagnosticsPath))
        }
    }

    nonisolated static let toggleNotification = "com.james.portside.dev.shelf.toggle"
    nonisolated static let turnOffNotification = "com.james.portside.dev.shelf.turnOff"
    nonisolated static let grantNotification = "com.james.portside.dev.shelf.grant"
    /// Runs from the grant hook.
    var onDeveloperGrant: () -> Void = {}

    /// Only while the opt-in is on: lets a terminal press the real control's
    /// action (`notifyutil -p`) without synthetic input, for timing runs.
    private func installHooks() {
        let grant: () -> Void = { [weak self] in MainActor.assumeIsolated { self?.onDeveloperGrant() } }
        for (name, action) in [(Self.toggleNotification, onToggle), (Self.turnOffNotification, turnOff), (Self.grantNotification, grant)] {
            var token: Int32 = 0
            let status = notify_register_dispatch(name, &token, .main) { _ in action() }
            if status == NOTIFY_STATUS_OK { hookTokens.append(token) }
        }
    }

    private func removeHooks() {
        for token in hookTokens { notify_cancel(token) }
        hookTokens = []
    }
}

/// Keeps a status item's click alive; `NSStatusItem` holds its target weakly.
private final class GroupIconTarget: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func clicked() { action() }
}

/// Deciding what is new on the bar. Pure.
enum MenuBarNewItems {
    /// The first look only learns what is already there.
    static func arrivals(drawn: Set<String>, known: Set<String>?, saved: Set<String>, portside: String) -> (known: Set<String>, arrivals: Set<String>) {
        let owners = drawn.filter { !$0.hasPrefix("com.apple.") && $0 != portside }
        guard let known else { return (owners.union(saved), []) }
        let fresh = owners.subtracting(known).subtracting(saved)
        return (known.union(owners), fresh)
    }
}

/// The rows of the Portside Bar. Pure.
enum MenuBarBarPlan {
    static func rows(groups: [MenuBarGroup], only: UUID?, eligible: Set<String>, byBundle: [String: [MenuBarOverflowPanel.Entry]], order: [String] = []) -> [MenuBarOverflowPanel.Row] {
        var used = Set<String>()
        var rows: [MenuBarOverflowPanel.Row] = []
        for group in groups where only == nil || group.id == only {
            let bundles = group.bundles.filter { eligible.contains($0) }
            used.formUnion(bundles)
            let entries = bundles.flatMap { byBundle[$0] ?? [] }
            if !entries.isEmpty { rows.append(.init(title: group.name, group: group.id, entries: entries)) }
        }
        if only == nil {
            let rest = MenuBarSavedOrder.sorted(eligible.subtracting(used).sorted(), saved: order).flatMap { byBundle[$0] ?? [] }
            if !rest.isEmpty { rows.append(.init(title: rows.isEmpty ? nil : "Other", entries: rest)) }
        }
        return rows
    }
}

/// Which processes have an item drawn on the menu bar right now, from
/// MenuBarAgent's own window (public Accessibility API, read only). Nil when
/// Accessibility is not allowed, the window cannot be read, or nothing is
/// drawn (a locked screen, a full screen app). Hidden items are not listed.
enum MenuBarDrawnOwners {
    static func read() async -> Set<pid_t>? {
        await Task.detached(priority: .utility) { readNow() }.value
    }

    struct Item: Sendable {
        let pid: pid_t
        let frame: CGRect
        /// Apple's own "more items" chevron: owned by the agent, no identifier.
        let isOverflowControl: Bool
        /// Apple's own items only: `com.apple.menuextra.wifi` and its spoken name.
        var identifier: String?
        var title: String?
    }

    nonisolated static func readNow() -> Set<pid_t>? {
        items().map { Set($0.map(\.pid)) }
    }

    static func barIsOverflowing() async -> Bool {
        await Task.detached(priority: .utility) { items()?.contains(where: \.isOverflowControl) ?? false }.value
    }

    /// `items()` with each item's real owner. On macOS 26 Control Center
    /// hosts every status item window, third-party ones too (titled
    /// "Item-0" and so on), so the window's owner is Control Center; an
    /// Accessibility hit test at the item's middle names the app. One call
    /// per hosted item, so only for paths that need the owner.
    nonisolated static func ownedItems() -> [Item]? {
        guard let items = items() else { return nil }
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27,
              let host = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first?.processIdentifier,
              AXIsProcessTrusted() else { return items }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        return items.map { item in
            guard item.pid == host else { return item }
            var element: AXUIElement?
            var pid: pid_t = 0
            guard AXUIElementCopyElementAtPosition(system, Float(item.frame.midX), Float(item.frame.midY), &element) == .success,
                  let element, AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return item }
            return Item(pid: pid, frame: item.frame, isOverflowControl: item.isOverflowControl)
        }
    }

    /// Every drawn item with its frame (Accessibility coordinates: x as AppKit, y from the top).
    nonisolated static func items() -> [Item]? {
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 {
            guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
            let layer = Int(CGWindowLevelForKey(.statusWindow))
            // Portside's own status items are Control Center's windows too;
            // a window of its own at this level is the notch strip.
            let own = getpid()
            return windows.compactMap { window in
                guard let level = window[kCGWindowLayer as String] as? Int, level == layer,
                      let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                      let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 0, frame.height > 0 else { return nil }
                return Item(pid: pid, frame: frame, isOverflowControl: false)
            }
        }
        guard AXIsProcessTrusted(),
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first else { return nil }
        let agentPID = agent.processIdentifier
        let app = AXUIElementCreateApplication(agentPID)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        return collect(windows: windows) { window in
            guard let children = attribute(window, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
            return children.map { child in
                // Everything the agent knows about the item in one round trip:
                // this runs for every item, every 1.5 s with the pill shape.
                let known = attributes(child, [kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, kAXIdentifierAttribute])
                var identifier = known[3] as? String
                var title: String?
                var next = (known[2] as? [AXUIElement])?.first
                var element = child
                var owner = agentPID
                while true {
                    var pid: pid_t = 0
                    guard AXUIElementGetPid(element, &pid) == .success else { break }
                    owner = pid
                    // Another app's item: its own process is not asked anything.
                    if pid != agentPID { break }
                    guard let inner = next else { break }
                    element = inner
                    guard AXUIElementGetPid(inner, &pid) == .success, pid == agentPID else { continue }
                    let deeper = attributes(inner, [kAXChildrenAttribute, kAXIdentifierAttribute, kAXDescriptionAttribute])
                    title = deeper[2] as? String
                    next = (deeper[0] as? [AXUIElement])?.first
                    identifier = (deeper[1] as? String) ?? (known[3] as? String)
                }
                return Item(pid: owner, frame: frame(position: known[0], size: known[1]) ?? .zero,
                            isOverflowControl: owner == agentPID && (identifier ?? "").isEmpty,
                            identifier: owner == agentPID ? identifier : nil, title: owner == agentPID ? title : nil)
            }
        }
    }

    /// Each display has its own window. A missing window read is unknown,
    /// not evidence that the control disappeared from every display.
    nonisolated static func collect<Window>(windows: [Window], read: (Window) -> [Item]?) -> [Item]? {
        var result: [Item] = []
        for window in windows {
            guard let items = read(window) else { return nil }
            result.append(contentsOf: items)
        }
        return result.isEmpty ? nil : result
    }

    nonisolated static func frame(position: CFTypeRef?, size: CFTypeRef?) -> CGRect? {
        guard let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        // A missing attribute comes back as an AXValue holding an error, which fails here.
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    private nonisolated static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// Several attributes in one call, in the order asked; all nil if it fails.
    private nonisolated static func attributes(_ element: AXUIElement, _ names: [String]) -> [CFTypeRef?] {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values) == .success,
              let read = values as? [CFTypeRef], read.count == names.count else { return Array(repeating: nil, count: names.count) }
        return read
    }
}
