import AppKit
import Combine
import OSLog

/// Where an item belongs (P2-MENU-05). Visible sits right of the shelf
/// separator, Hidden between the Always Hidden separator and the shelf
/// separator, Always Hidden left of the Always Hidden separator.
enum MenuBarSection: String, CaseIterable, Identifiable, Sendable, Codable {
    case visible, hidden, alwaysHidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .visible: "Visible"
        case .hidden: "Hidden"
        case .alwaysHidden: "Always Hidden"
        }
    }

    var symbolName: String {
        switch self {
        case .visible: "eye"
        case .hidden: "eye.slash"
        case .alwaysHidden: "eye.trianglebadge.exclamationmark"
        }
    }
}

/// The horizontal extents of Portside's own separators, in screen points,
/// while both are collapsed.
struct MenuBarBars: Equatable, Sendable {
    var separator: ClosedRange<Double>
    /// Nil while Always Hidden is off.
    var alwaysHiddenSeparator: ClosedRange<Double>?
}

/// Saved item assignments, in Portside's own defaults. An item with no entry
/// has no saved choice and is treated as Visible. Entries survive turning the
/// module off and an owner restart (the key is bundle ID plus item key).
struct MenuBarLayoutStore {
    static let key = "menuBarLayout.assignments"
    /// Caps what a damaged defaults entry can cost.
    static let limit = 500

    let defaults: UserDefaults
    var ownBundle = Bundle.main.bundleIdentifier ?? "com.james.portside"

    /// Portside is never in a hidden section: macOS hides whole apps, so its
    /// menu bar icon would go too, and that is the way back to the others.
    var assignments: [String: MenuBarSection] {
        guard let raw = defaults.dictionary(forKey: Self.key) as? [String: String] else { return [:] }
        var result: [String: MenuBarSection] = [:]
        for (id, value) in raw.prefix(Self.limit) {
            guard let section = MenuBarSection(rawValue: value),
                  section == .visible || MenuBarLayoutService.bundle(of: id) != ownBundle.lowercased() else { continue }
            result[id] = section
        }
        return result
    }

    func set(_ section: MenuBarSection, for id: String) {
        var raw = (defaults.dictionary(forKey: Self.key) as? [String: String]) ?? [:]
        guard raw[id] != nil || raw.count < Self.limit else { return }
        raw[id] = section.rawValue
        defaults.set(raw, forKey: Self.key)
    }

    func forget(_ id: String) {
        var raw = (defaults.dictionary(forKey: Self.key) as? [String: String]) ?? [:]
        raw[id] = nil
        defaults.set(raw, forKey: Self.key)
    }

    func reset() { defaults.removeObject(forKey: Self.key) }

    func replaceAll(_ assignments: [String: MenuBarSection]) {
        defaults.set(assignments.mapValues(\.rawValue), forKey: Self.key)
    }

    /// Item IDs and sections only; no titles, paths or app data.
    func exportJSON() -> String {
        let object: [String: Any] = ["version": 1, "assignments": assignments.mapValues(\.rawValue)]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Pure rules for sections and the moves between them.
enum MenuBarLayoutPlanner {
    enum Marker: Equatable, Sendable { case separator, alwaysHiddenSeparator }

    struct Move: Equatable, Sendable {
        let id: String
        let target: MenuBarSection
        let marker: Marker
        let side: MenuBarDropSide
    }

    /// The section an item sits in now, or nil if it overlaps a separator.
    static func section(of slot: MenuBarSlot, bars: MenuBarBars) -> MenuBarSection? {
        section(centerX: (slot.minX + slot.maxX) / 2, bars: bars)
    }

    static func section(centerX x: Double, bars: MenuBarBars) -> MenuBarSection? {
        let first = bars.separator
        if x > first.upperBound { return .visible }
        if x >= first.lowerBound { return nil }
        guard let second = bars.alwaysHiddenSeparator else { return .hidden }
        if x > second.upperBound { return .hidden }
        if x >= second.lowerBound { return nil }
        return .alwaysHidden
    }

    /// With Always Hidden off, those items are held in Hidden. The saved
    /// choice is kept, so switching it on again moves them back.
    static func effective(_ saved: MenuBarSection?, alwaysHiddenOn: Bool) -> MenuBarSection {
        let section = saved ?? .visible
        return section == .alwaysHidden && !alwaysHiddenOn ? .hidden : section
    }

    static func move(to section: MenuBarSection, id: String) -> Move {
        switch section {
        case .visible: Move(id: id, target: section, marker: .separator, side: .after)
        case .hidden: Move(id: id, target: section, marker: .separator, side: .before)
        case .alwaysHidden: Move(id: id, target: section, marker: .alwaysHiddenSeparator, side: .before)
        }
    }

    /// Movable items that are not in the section they belong to, left to
    /// right. Items that cannot move are never listed.
    static func pending(slots: [(slot: MenuBarSlot, movable: Bool)], bars: MenuBarBars, saved: [String: MenuBarSection]) -> [Move] {
        let alwaysHiddenOn = bars.alwaysHiddenSeparator != nil
        return slots.compactMap { entry in
            guard entry.movable else { return nil }
            let want = effective(saved[entry.slot.id], alwaysHiddenOn: alwaysHiddenOn)
            guard let now = section(of: entry.slot, bars: bars), now != want else { return nil }
            return move(to: want, id: entry.slot.id)
        }
    }
}

/// A block a menu row can run; the row retains it.
final class MenuBarMenuAction: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func run() { action() }
}

/// Which profile a display set calls for. Pure.
enum MenuBarProfilePlan {
    static func match(profiles: [MenuBarProfile], displays: String, active: UUID?) -> UUID? {
        guard let found = profiles.first(where: { $0.displayKey == displays }), found.id != active else { return nil }
        return found.id
    }
}

/// Which item a Command-drag holds and where it ended up. Pure.
enum MenuBarDragRules {
    static func owner(atX x: CGFloat, items: [MenuBarDrawnOwners.Item]) -> pid_t? {
        items.first { $0.frame.width > 0 && x >= $0.frame.minX && x <= $0.frame.maxX }?.pid
    }

    /// An app's items land together or split. On a split the section that is
    /// not the saved one is where the dragged item went.
    static func landingSection(frames: [CGRect], bars: MenuBarBars, saved: MenuBarSection) -> MenuBarSection? {
        let sections = Set(frames.compactMap { MenuBarLayoutPlanner.section(centerX: $0.midX, bars: bars) })
        if sections.count == 1 { return sections.first }
        return sections.first { $0 != saved }
    }
}

/// What the layout needs from the shelf. The live one is `MenuBarShelf`.
@MainActor
protocol MenuBarLayoutBars: AnyObject {
    var isRunning: Bool { get }
    var alwaysHiddenEnabled: Bool { get }
    var mode: MenuBarShelf.Mode { get }
    var onFailOpen: (@MainActor () -> Void)? { get set }
    func barFrames() -> MenuBarBars?
    func setAlwaysHidden(_ on: Bool)
    func openForLayout()
    func closeAfterLayout()
    func hide()
    func reveal()
    func showAlwaysHidden()
    var alwaysHiddenShown: Bool { get }
    var hidesByMembership: Bool { get }
    func membershipDidChange()
}

extension MenuBarLayoutBars {
    var hidesByMembership: Bool { false }
    func membershipDidChange() {}
    func reveal() {}
    func showAlwaysHidden() {}
    var alwaysHiddenShown: Bool { false }
}

extension MenuBarShelf: MenuBarLayoutBars {}

/// What the Menu Bar Layout editor shows and does. Movement is MENU-04's:
/// every placement is one verified Cmd-drag from `MenuBarReorderService`, aimed
/// at a Portside separator, run one at a time. The shelf supplies the
/// separators and keeps its own recovery; this adds only the saved choices and
/// the order of drags. A drop in the editor moves its one item right away.
@MainActor
final class MenuBarLayoutService: ObservableObject {
    struct Row: Identifiable, Equatable {
        let slot: MenuBarSlot
        /// Whether Portside may move it at all, and why not.
        let support: MenuBarMoveSupport
        /// Why it can never be assigned (system item, no open action), nil if only
        /// its current position is the problem.
        let structural: String?
        let saved: MenuBarSection?
        /// Where it sits now, nil if unknown (no separators, or on a separator).
        let current: MenuBarSection?
        /// Hiding follows the saved section, so position does not matter.
        var byMembership = false
        /// Visible, but macOS is not drawing it.
        var isOffBar = false

        var id: String { slot.id }
        var canAssign: Bool { structural == nil }
        /// Shown in a section strip.
        var isListed: Bool { byMembership ? !isOffBar : slot.reachable }
        /// Where the editor draws it: where it really is, so a strip is
        /// never a promise. The saved choice only fills in when it straddles
        /// a separator.
        var section: MenuBarSection { current ?? saved ?? .visible }
        /// Off screen now, but would be movable if it were on screen.
        var isOffScreen: Bool { !isListed && structural == nil }
        var canDrag: Bool { canAssign && (byMembership || support.isMovable) }
        /// Why it cannot be dragged, nil if it can.
        var blockedReason: String? {
            if let structural { return structural }
            if !byMembership, case .unsupported(let reason) = support { return reason }
            return nil
        }
    }

    enum Message {
        static let off = "Menu Bar Layout is turned off."
        static let busy = "A layout change is already running."
        static let denied = MenuBarReorderService.Message.denied
        static let noShelf = "Turn the Menu Bar Shelf on first. Sections need its separators."
        static let noBars = "The shelf separators are not visible or are out of order. Turn the shelf off and on to reset them, then try again."
    }

    struct ApplyReport: Equatable {
        var moved = 0
        var failure: String?
        /// Items still out of place that Portside will not move, with why.
        var stranded: [String] = []
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var missing: [String] = []
    @Published private(set) var status: String?
    @Published private(set) var isBusy = false
    @Published private(set) var isActive = false
    @Published private(set) var alwaysHiddenOn = false
    @Published private(set) var barsReady = false
    var hidesByMembership: Bool { shelf.hidesByMembership }

    /// Why an item cannot go to a section, nil if it can.
    func refusal(_ id: String, into section: MenuBarSection) -> String? {
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        if let reason = row.blockedReason { return reason }
        guard hidesByMembership else { return nil }
        let bundle = Self.bundle(of: id)
        if section != .visible {
            if MenuBarSystemExtra.isTimeMachine(row.slot.item) { return MenuBarSystemExtra.neverHidden }
            if bundle == currentBundle.lowercased() { return MenuBarSystemExtra.portsideStaysNote }
            if let note = MenuBarSystemExtra.staysNote(row.slot.item) { return note }
        } else if row.section == .visible, MenuBarDrawnSlots.fixed.contains(bundle) {
            return "macOS keeps \(row.slot.item.displayTitle) at the right end of the menu bar."
        }
        return nil
    }

    /// What an icon in Visible cannot do, shown on it before anyone tries.
    enum Limit: Equatable {
        /// Can change places, but never goes into a hidden section.
        case staysVisible
        case fixed

        var label: String {
            switch self {
            case .staysVisible: return "Can't be hidden"
            case .fixed: return "Can't be moved or hidden"
            }
        }
    }

    /// Nil for an icon that can be hidden.
    func limit(for row: Row) -> Limit? {
        if row.blockedReason != nil { return .fixed }
        return refusal(row.id, into: .hidden) == nil ? nil : .staysVisible
    }

    /// Says why a drag was turned down.
    func explain(_ reason: String) { status = reason }

    /// The last place `id` can take among `others`: macOS keeps some icons at
    /// the right end, and a drop past them would never land.
    func lastPlace(for id: String, in section: MenuBarSection, among others: [Row]) -> Int {
        guard hidesByMembership, section == .visible, !MenuBarDrawnSlots.fixed.contains(Self.bundle(of: id)) else { return others.count }
        return others.count - others.reversed().prefix { MenuBarDrawnSlots.fixed.contains(Self.bundle(of: $0.id)) }.count
    }

    /// Apps in a hidden section that macOS draws anyway, so the editor can say
    /// why the menu bar has an icon that Visible does not.
    var stillShownNames: [String] {
        guard hidesByMembership else { return [] }
        return rows.filter { $0.section != .visible && $0.slot.isDrawn == true && hiddenAtRead.contains(Self.bundle(of: $0.id)) }.map(\.slot.item.displayTitle)
    }

    func menuBarOnlyNote(for row: Row) -> String? {
        if hidesByMembership, MenuBarSystemExtra.isTimeMachine(row.slot.item) { return MenuBarSystemExtra.neverHidden }
        guard row.section != .visible, wontOpenHidden(row) else { return nil }
        return "\(row.slot.item.displayTitle). \(MenuBarBarCaption.advice)"
    }

    /// Its app answers only a click on the real icon, so in a hidden section
    /// it can be seen but not used.
    func wontOpenHidden(_ row: Row) -> Bool {
        hidesByMembership && arrangement.opensOnlyFromMenuBar(Self.bundle(of: row.id))
    }

    /// Why this copy of Portside cannot hide anything at all.
    var hidingBlockedReason: String? {
        hidesByMembership ? MenuBarAssertionPlan.locationProblem(bundlePath: Bundle.main.bundlePath) : nil
    }
    /// Accessibility is denied or was revoked, so no items can be listed.
    @Published private(set) var accessDenied = false
    @Published private(set) var pendingCount = 0
    /// Items you placed that are no longer where you put them.
    @Published private(set) var driftCount = 0
    /// Title of the item a drop is moving right now.
    @Published private(set) var movingTitle: String?
    /// The editor is on screen, so everything stays shown and rehide waits.
    private(set) var isEditing = false
    /// The shelf was closed when editing began, so it closes again after.
    private var hideWhenDone = false
    /// Saves the Always Hidden switch.
    var persistAlwaysHidden: ((Bool) -> Void)?
    /// Automatic puts saved order back before each reveal. Manual never moves
    /// anything on its own; a drop in the editor still moves what it names.
    var movesRealItems: () -> Bool = { true }
    /// MenuBarAgent's table once the file is granted, else order uses drags.
    var positionTable: MenuBarPositionStoring?
    /// Group icons follow this.
    var onGroupsChanged: () -> Void = {}
    var currentBundle = Bundle.main.bundleIdentifier ?? "com.james.portside"
    private let arrangement: MenuBarArrangementStore
    @Published private(set) var groups: [MenuBarGroup] = []
    @Published private(set) var profiles: [MenuBarProfile] = []
    @Published private(set) var activeProfileID: UUID?
    private var dragRestore: Task<Void, Never>?
    private var tableReload: Task<Void, Never>?
    var reloadDelay: Duration = .milliseconds(600)
    /// How long macOS takes to redraw the bar after a change.
    var redrawDelay: Duration = .milliseconds(1500)
    private var rereadTask: Task<Void, Never>?
    /// Portside's menu bar icon in Accessibility coordinates, and its
    /// display's width. Nil without one.
    var controlPlace: () -> (frame: CGRect, display: ClosedRange<Double>)? = { nil }
    var drawnItems: @Sendable () async -> [MenuBarDrawnOwners.Item]? = {
        await Task.detached(priority: .utility) { MenuBarDrawnOwners.ownedItems() }.value
    }
    /// Lets a new icon settle, and covers several apps opening at once.
    var controlDelay: Duration = .seconds(3)
    var moveControl: () -> Void = {}
    /// Moves in a row that did not work, so a bar that ignores them is left alone.
    private var controlMoves = 0
    private static let maxControlMoves = 2
    private var controlTask: Task<Void, Never>?
    private var launchObserver: AnyCancellable?
    /// The Visible order just chosen, shown until the bar is read again.
    private var pendingVisible: [String]?
    /// What was being hidden when positions were last read. An app moved to
    /// Visible since then is not missing, only not read yet.
    private var hiddenAtRead: Set<String> = []
    private var profileHotKeys: [HotKey] = []
    private var dragMonitor: Any?
    private var pressedBundle: String?
    private var dragRevealed = false
    private var adoptTask: Task<Void, Never>?
    private var hideAfterDrag = false

    private let reorder: MenuBarReorderService
    private let shelf: MenuBarLayoutBars
    private let store: MenuBarLayoutStore
    private let settle: Duration
    private let osMajor: Int
    private let log = Logger(subsystem: "com.james.portside", category: "menubar-layout")

    init(
        reorder: MenuBarReorderService,
        shelf: MenuBarLayoutBars,
        defaults: UserDefaults = .standard,
        settle: Duration = MenuBarReorderService.settleDelay,
        osMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) {
        self.reorder = reorder
        self.shelf = shelf
        self.store = MenuBarLayoutStore(defaults: defaults)
        self.arrangement = MenuBarArrangementStore(defaults: defaults)
        groups = arrangement.groups
        profiles = arrangement.profiles
        activeProfileID = arrangement.activeProfileID
        self.settle = settle
        self.osMajor = osMajor
    }

    var unavailableReason: String? { isActive ? nil : Message.off }
    var exportedLayout: String { store.exportJSON() }

    func activate() {
        isActive = true
        shelf.onFailOpen = { [weak self] in self?.syncShelfState() }
        if shelf.hidesByMembership {
            watchCommandDrags()
            // A new app's icon lands left of Portside's. The launch notification
            // leaves out apps that live only in the menu bar; this list has them.
            launchObserver = NSWorkspace.shared.publisher(for: \.runningApplications).map(\.count)
                .scan((0, 0)) { ($0.1, $1) }.filter { $0.1 > $0.0 }.dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.keepControlAtEnd() } }
            keepControlAtEnd()
        }
        registerProfileHotKeys()
    }

    /// Always Hidden goes back to collapsed so nothing stays clipped by a
    /// module that is off. Saved choices stay.
    func deactivate() {
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
        dragMonitor = nil
        adoptTask?.cancel()
        dragRestore?.cancel()
        tableReload?.cancel()
        rereadTask?.cancel()
        controlTask?.cancel()
        launchObserver = nil
        pendingVisible = nil
        hiddenAtRead = []
        profileHotKeys = []
        shelf.setAlwaysHidden(false)
        shelf.onFailOpen = nil
        isActive = false
        rows = []
        missing = []
        status = nil
        alwaysHiddenOn = false
        barsReady = false
        accessDenied = false
        pendingCount = 0
        driftCount = 0
        isEditing = false
        hideWhenDone = false
    }

    /// The editor appeared. Shows every item and keeps them shown, because a
    /// clipped item has no position to list or drag from.
    func beginEditing() async {
        guard isActive else { return }
        if !isEditing {
            isEditing = true
            hideWhenDone = shelf.mode == .hidden
        }
        await refresh()
    }

    /// The editor went away. Puts the shelf back how editing found it, after
    /// any drag still running.
    func endEditing() {
        guard isEditing else { return }
        isEditing = false
        if !isBusy { finishEditing() }
    }

    private func finishEditing() {
        shelf.closeAfterLayout()
        if hideWhenDone {
            hideWhenDone = false
            shelf.hide()
        }
    }

    /// Lists every item the menu bar reports. Items the shelf is clipping
    /// have no usable position, so the shelf is shown first (a fail-open
    /// direction), like a move does. Hiding by membership lists them anyway,
    /// and looking at the editor must not open anything.
    func refresh() async {
        guard isActive, !isBusy, !reorder.isBusy else { return }
        if shelf.isRunning, !shelf.hidesByMembership {
            shelf.openForLayout()
            try? await Task.sleep(for: settle)
        }
        await reorder.refresh()
        noteRead()
        rebuild()
    }

    /// Reads the bar again once macOS has redrawn it, so the editor ends up
    /// showing what is really there. One read per burst of changes.
    func rereadSoon() {
        guard isActive, hidesByMembership else { return }
        rereadTask?.cancel()
        let delay = tableReload == nil ? redrawDelay : redrawDelay + reloadDelay
        rereadTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isActive, !self.isBusy, !self.reorder.isBusy else { return }
            await self.reorder.reload()
            guard !Task.isCancelled, self.isActive else { return }
            self.noteRead()
            self.rebuild()
            self.keepControlAtEnd()
        }
    }

    var controlStaysAtEnd: Bool { hidesByMembership && controlPlace() != nil }

    /// Looks once, a moment from now, and moves the icon back only if another
    /// one is really drawn left of it. Moving looks again, to check.
    func keepControlAtEnd() {
        guard isActive, hidesByMembership else { return }
        controlTask?.cancel()
        controlTask = Task { [weak self, controlDelay] in
            try? await Task.sleep(for: controlDelay)
            guard !Task.isCancelled, let self, self.isActive, !self.isBusy, self.pressedBundle == nil, self.tableReload == nil else { return }
            guard let place = self.controlPlace() else { return }
            let items = await self.drawnItems() ?? []
            guard !Task.isCancelled, self.isActive else { return }
            let crowded = MenuBarControlPlace.isCrowded(control: place.frame, items: items, display: place.display, own: getpid())
            guard crowded == true else {
                self.log.info("menu bar icon at x \(Int(place.frame.minX)): \(crowded == nil ? "not found on the bar" : "at the left end", privacy: .public)")
                if crowded == false { self.controlMoves = 0 }
                return
            }
            guard self.controlMoves < Self.maxControlMoves else {
                self.log.info("menu bar icon did not go to the left end; leaving it until the next launch")
                return
            }
            self.controlMoves += 1
            self.log.info("moving the menu bar icon to the left end")
            self.moveControl()
            self.keepControlAtEnd()
        }
    }

    private func noteRead() {
        pendingVisible = nil
        hiddenAtRead = shelf.mode == .hidden
            ? Set(store.assignments.filter { $0.value != .visible }.keys.map(Self.bundle(of:)))
            : []
    }

    func setAlwaysHidden(_ on: Bool) {
        guard isActive, shelf.isRunning else { return }
        shelf.setAlwaysHidden(on)
        persistAlwaysHidden?(on)
        syncShelfState()
        status = on ? "Always Hidden is on until Portside quits." : "Always Hidden is off. Its items moved to Hidden."
        rebuild()
        // Switching it on clips its side; the open editor still needs to see it.
        if on, isEditing { Task { await refresh() } }
    }

    /// Saves the choice without moving anything. The editor uses `drop`.
    func assign(_ id: String, to section: MenuBarSection) {
        guard isActive, let row = rows.first(where: { $0.id == id }) else { return }
        if let reason = row.structural {
            status = reason
            return
        }
        store.set(section, for: id)
        rebuild()
        status = "Saved."
    }

    func forget(_ id: String) {
        store.forget(id)
        rebuild()
    }

    /// Drops every saved choice for an item not in the menu bar now.
    func forgetMissing() {
        missing.forEach(store.forget)
        rebuild()
    }

    /// The app behind a saved item ID (`bundle:#index`), by name when it is
    /// installed, else the bundle ID.
    nonisolated static func appName(forItem id: String) -> String {
        let bundle = id.components(separatedBy: ":#").first ?? id
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return bundle }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// A drop in the editor: one verified drag, right now. Lands just left of
    /// `beforeID`, or at the separator edge of `section` when there is none.
    /// The choice is saved only after the item is confirmed there, so a failed
    /// drag leaves the strip showing the truth. Dropping into Always Hidden
    /// turns that section on for this session.
    @discardableResult
    func drop(_ id: String, into section: MenuBarSection, before beforeID: String? = nil) async -> Result<Void, CommandFailure> {
        if let reason = guardIdle() { return fail(reason) }
        guard beforeID != id, let row = rows.first(where: { $0.id == id }) else { return .success(()) }
        if let reason = row.blockedReason { return fail(reason) }
        if shelf.hidesByMembership { return await dropByMembership(row, into: section, before: beforeID) }
        if beforeID == nil, row.current == section { return .success(()) }
        isBusy = true
        movingTitle = row.slot.item.displayTitle
        defer {
            isBusy = false
            movingTitle = nil
            if !isEditing { finishEditing() }
            rebuild()
        }
        if section == .alwaysHidden, !shelf.alwaysHiddenEnabled {
            shelf.setAlwaysHidden(true)
            syncShelfState()
        }
        shelf.openForLayout()
        // The bar needs a moment to lay out after the separators collapse.
        try? await Task.sleep(for: settle)
        await reorder.reload()
        if reorder.accessDenied { return fail(Message.denied) }
        guard let slot = reorder.rows.first(where: { $0.id == id && $0.support.isMovable })?.slot else {
            return fail(MenuBarReorderService.Message.stale)
        }
        let failure: String?
        if let beforeID {
            failure = await reorder.place(id, before: beforeID)
        } else {
            guard shelf.barFrames() != nil else { return fail(Message.noBars) }
            let move = MenuBarLayoutPlanner.move(to: section, id: id)
            failure = await reorder.place(slot, side: move.side, marker: marker(move.marker))
        }
        if let failure { return fail(failure) }
        store.set(section, for: id)
        status = "Moved \(slot.item.displayTitle) to \(section.title)."
        return .success(())
    }

    /// What the layout editor does on release: `order` is the whole section as
    /// it should read, left to right, with `id` in it.
    @discardableResult
    func arrange(_ id: String, into section: MenuBarSection, order: [String]) async -> Result<Void, CommandFailure> {
        guard let index = order.firstIndex(of: id) else { return .success(()) }
        guard shelf.hidesByMembership else {
            return await drop(id, into: section, before: order.indices.contains(index + 1) ? order[index + 1] : nil)
        }
        if let reason = guardIdle() { return fail(reason) }
        guard let row = rows.first(where: { $0.id == id }) else { return .success(()) }
        if let reason = row.blockedReason { return fail(reason) }
        return await arrangeByMembership(row, into: section, order: order.map(Self.bundle(of:)), positioned: true)
    }

    /// One place left or right in its own section, for the keyboard and VoiceOver.
    func nudge(_ id: String, by step: Int) async {
        guard let row = rows.first(where: { $0.id == id }) else { return }
        var order = rows.filter { $0.isListed && $0.section == row.section }.map(\.id)
        guard let from = order.firstIndex(of: id), order.indices.contains(from + step) else { return }
        order.swapAt(from, from + step)
        await arrange(id, into: row.section, order: order)
    }

    private func dropByMembership(_ row: Row, into section: MenuBarSection, before beforeID: String?) async -> Result<Void, CommandFailure> {
        let bundle = Self.bundle(of: row.id)
        var order = displayed(section).filter { $0 != bundle }
        if let before = beforeID.map(Self.bundle(of:)), let index = order.firstIndex(of: before) {
            order.insert(bundle, at: index)
        } else {
            order.insert(bundle, at: section == .visible ? 0 : order.count)
        }
        return await arrangeByMembership(row, into: section, order: order, positioned: beforeID != nil)
    }

    /// macOS hides by app, so an app's items always move together. Sections and
    /// the order of hidden icons are only saved: those icons are not on screen,
    /// so there is nothing to drag. A real drag happens for a Visible icon given
    /// a new place while Layout Access is missing.
    private func arrangeByMembership(_ row: Row, into section: MenuBarSection, order: [String], positioned: Bool) async -> Result<Void, CommandFailure> {
        if let reason = refusal(row.id, into: section) { return fail(reason) }
        let from = row.section
        let bundle = Self.bundle(of: row.id)
        let checkpoint = Checkpoint(assignments: store.assignments, order: arrangement.order, groups: groups)
        assignApp(of: row.id, to: section)
        if section == .alwaysHidden, !shelf.alwaysHiddenEnabled {
            shelf.setAlwaysHidden(true)
            persistAlwaysHidden?(true)
            syncShelfState()
        }
        saveOrder(order, of: bundle, in: section)
        undoState = checkpoint
        if from != section { shelf.membershipDidChange() }
        status = nil
        if section == .visible { pendingVisible = order }
        rebuild()
        defer { rereadSoon() }
        guard section == .visible || hiddenItemsUseMenuBar() else { return .success(()) }
        let isApple = bundle.hasPrefix("apple.") || MenuBarSystemExtra.staysNote(row.slot.item) != nil
        let hasPlace = !isApple || positionTable?.read().map { MenuBarOrderPlanner.moduleKey(bundle, table: $0) != nil } ?? false
        if hasPlace, writeOrderToTable() != nil { return .success(()) }
        // Only a real drag moves the rest, and Apple's only when the bar can be read.
        if isApple || bundle == currentBundle.lowercased() { guard knowsDrawn else { return .success(()) } }
        guard section == .visible, positioned, !isBusy, !reorder.isBusy else { return .success(()) }
        isBusy = true
        defer {
            isBusy = false
            movingTitle = nil
            pendingVisible = nil
            if !isEditing { finishEditing() }
            rebuild()
        }
        // You asked again, so an icon that would not move before gets another try.
        await reorder.reload(clearFailures: true)
        // An icon that was hidden takes a moment to be drawn again.
        var waits = from == .visible ? 0 : 6
        while waits > 0, reorder.rows.first(where: { $0.id == row.id })?.support.isMovable != true {
            waits -= 1
            try? await Task.sleep(for: settle)
            await reorder.reload()
        }
        // Apple's items cannot all be moved, but anything can go beside them.
        let visible = Set(rows.filter { $0.section == .visible }.map(\.id))
        let drawn = reorder.rows.filter { visible.contains($0.id) && ($0.support.isMovable || $0.slot.isDrawn == true) }.map(\.id)
        guard let index = order.firstIndex(of: bundle) else { return .success(()) }
        let next = order[(index + 1)...].lazy.compactMap { name in drawn.first { Self.bundle(of: $0) == name } }.first
        let previous = order[..<index].reversed().lazy.compactMap { name in drawn.last { Self.bundle(of: $0) == name } }.first
        let position = drawn.firstIndex(of: row.id)
        if let position {
            if let next, position + 1 < drawn.count, drawn[position + 1] == next { return .success(()) }
            if next == nil, position == drawn.count - 1 { return .success(()) }
        }
        undoState = nil
        log.info("menu bar order: dragging \(row.id, privacy: .public)")
        movingTitle = row.slot.item.displayTitle
        let failure: String?
        if let next {
            failure = await reorder.place(row.id, before: next)
        } else if let previous {
            failure = await reorder.place(row.id, after: previous)
        } else {
            failure = nil
        }
        if let failure { return fail(failure) }
        return .success(())
    }

    // MARK: Undo

    private struct Checkpoint {
        let assignments: [String: MenuBarSection]
        let order: [MenuBarSection: [String]]
        let groups: [MenuBarGroup]
    }

    /// Before the last change in the editor or the Portside Bar. Cleared by a
    /// real drag, which saved choices alone cannot take back.
    @Published private var undoState: Checkpoint?
    var canUndo: Bool { undoState != nil && !isBusy }

    func undo() {
        guard isActive, !isBusy, let last = undoState else { return }
        undoState = nil
        pendingVisible = nil
        store.replaceAll(last.assignments)
        arrangement.order = last.order
        if groups != last.groups { saveGroups(last.groups) }
        shelf.membershipDidChange()
        writeOrderToTable()
        status = nil
        rebuild()
        rereadSoon()
    }

    // MARK: Saved order

    /// False while hidden icons open only in the Portside Bar: their order is
    /// then Portside's own list and the real menu bar never needs it.
    var hiddenItemsUseMenuBar: () -> Bool = { true }

    /// The apps of a section as the editor shows them, left to right.
    private func displayed(_ section: MenuBarSection) -> [String] {
        MenuBarSavedOrder.sorted(rows.filter { $0.section == section }.map { Self.bundle(of: $0.id) }, saved: [])
    }

    private func saveOrder(_ bundles: [String], of moved: String, in section: MenuBarSection) {
        var order = arrangement.order
        for key in MenuBarSection.allCases where key != section { order[key]?.removeAll { $0 == moved } }
        // Apps that are not running keep their place among those that are.
        let absent = (order[section] ?? []).filter { !bundles.contains($0) }
        // An app without a bundle ID is known only by its process, which is new each time.
        order[section] = MenuBarSavedOrder.sorted(bundles + absent, saved: []).filter { !$0.hasPrefix("pid") }
        arrangement.order = order
    }

    /// Icons rearranged in the Portside Bar itself: one row of it, left to right.
    func setBarOrder(_ bundles: [String], group: UUID?) {
        guard isActive else { return }
        let checkpoint = Checkpoint(assignments: store.assignments, order: arrangement.order, groups: groups)
        if let group {
            saveGroups(groups.map { var next = $0; if next.id == group { next.bundles = MenuBarSavedOrder.merging(bundles, into: next.bundles) }; return next })
        } else {
            var order = arrangement.order
            for section in MenuBarSection.allCases {
                let members = Set(store.assignments.filter { $0.value == section }.keys.map(Self.bundle(of:)))
                let shown = bundles.filter(members.contains)
                guard !shown.isEmpty else { continue }
                order[section] = MenuBarSavedOrder.merging(shown, into: MenuBarSavedOrder.sorted((order[section] ?? []) + shown, saved: []))
            }
            arrangement.order = order
        }
        undoState = checkpoint
        rebuild()
    }

    /// Everything in a section, by saved assignment. Unassigned apps are Visible.
    private func members(of section: MenuBarSection) -> [String] {
        var bySection: [String: MenuBarSection] = [:]
        for row in rows where !Self.bundle(of: row.id).hasPrefix("apple.") && !Self.bundle(of: row.id).hasPrefix(MenuBarDrawnSlots.extraPrefix) { bySection[Self.bundle(of: row.id)] = row.saved ?? .visible }
        for (id, value) in store.assignments where !Self.bundle(of: id).hasPrefix("apple.") { bySection[Self.bundle(of: id)] = value }
        for bundle in arrangement.order[.visible] ?? [] where bySection[bundle] == nil { bySection[bundle] = .visible }
        let playing = Self.bundle(of: MenuBarSystemExtra.nowPlayingItem.id)
        return bySection.filter {
            $0.value == section && $0.key != currentBundle.lowercased() && $0.key != playing
                && !$0.key.hasPrefix("apple.") && !$0.key.hasPrefix(MenuBarDrawnSlots.extraPrefix)
        }.keys.sorted()
    }

    /// The whole bar left to right: Always Hidden, its divider, Hidden, the
    /// divider, Visible. Saved order first, the rest as they stand.
    func desiredOrder(table: [String: Double]) -> [String] {
        let saved = arrangement.order
        func ordered(_ section: MenuBarSection) -> [String] {
            let members = Set(self.members(of: section))
            let chosen = (saved[section] ?? []).filter { members.contains($0) }
            let rest = MenuBarOrderPlanner.observedOrder(table: table, members: members.subtracting(chosen))
            return chosen + rest
        }
        let prefix = "\(MenuBarOrderPlanner.prefix)\(currentBundle)::"
        var out = ordered(.alwaysHidden)
        if shelf.alwaysHiddenEnabled { out.append(prefix + StatusItemShelfSurface.alwaysHiddenName) }
        out += ordered(.hidden)
        out.append(prefix + StatusItemShelfSurface.separatorName)
        // Apple's icons and Portside's logo have places of their own among the
        // visible ones. The clock and Control Center never move.
        let visible = Set(members(of: .visible))
        let chosen = (saved[.visible] ?? []).compactMap { bundle -> String? in
            if visible.contains(bundle) { return bundle }
            if bundle == currentBundle.lowercased() { return prefix + Self.logoName }
            return MenuBarDrawnSlots.fixed.contains(bundle) ? nil : MenuBarOrderPlanner.moduleKey(bundle, table: table)
        }
        out += chosen + MenuBarOrderPlanner.observedOrder(table: table, members: visible.subtracting(chosen))
        // The icon that opens the others stays left of them all.
        return [prefix + MenuBarControlPlace.saved(store.defaults).name] + out
    }

    /// What macOS calls the logo's status item: the first unnamed one.
    private static let logoName = "Item-0"

    /// The lowercased name of an app's program. macOS files some apps' icons
    /// under it instead of their bundle ID.
    var programName: (String) -> String? = { bundle in
        NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier?.lowercased() == bundle }?.executableURL?.lastPathComponent.lowercased()
    }

    /// Nil when there is no table to write. Otherwise whether it changed.
    @discardableResult
    private func writeOrderToTable() -> Bool? {
        guard let positionTable, let table = positionTable.read() else {
            log.info("menu bar order: no access to the order file")
            return nil
        }
        let changes = MenuBarOrderPlanner.changes(table: table, desired: desiredOrder(table: table), program: programName)
        guard !changes.isEmpty else { return false }
        guard positionTable.write(changes) else {
            log.error("menu bar order: could not write the order file")
            return nil
        }
        log.info("menu bar order: wrote \(changes.count) places")
        scheduleTableReload()
        return true
    }

    /// Several edits in a row relaunch MenuBarAgent once.
    private func scheduleTableReload() {
        tableReload?.cancel()
        tableReload = Task { [weak self, reloadDelay] in
            try? await Task.sleep(for: reloadDelay)
            guard !Task.isCancelled else { return }
            self?.positionTable?.reload()
            self?.tableReload = nil
        }
    }

    /// Just before a reveal, so items appear in order. Cursor-free through the
    /// table. Without it, a Command-drag per drifted item once they are drawn.
    func restoreOrderBeforeReveal() {
        guard isActive, shelf.hidesByMembership, movesRealItems(), !isBusy, !reorder.isBusy, pressedBundle == nil else { return }
        if writeOrderToTable() != nil { return }
        guard !arrangement.order.isEmpty else { return }
        dragRestore?.cancel()
        dragRestore = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            await self?.restoreOrderByDragging()
        }
    }

    private func restoreOrderByDragging() async {
        guard !isBusy, !reorder.isBusy, pressedBundle == nil else { return }
        isBusy = true
        defer { isBusy = false }
        await reorder.reload()
        let movable = reorder.rows.filter(\.support.isMovable)
        let current = movable.map(\.id)
        var byBundle: [String: [String]] = [:]
        for id in current { byBundle[Self.bundle(of: id), default: []].append(id) }
        let bundles = desiredOrder(table: [:]).filter { !$0.hasPrefix(MenuBarOrderPlanner.prefix) }
        let steps = MenuBarLayoutRules.plan(current: current, desired: bundles.flatMap { byBundle[$0] ?? [] })
        // A big drift is not fixed by taking the pointer for this long.
        guard steps.count <= Self.maxOrderDrags else {
            status = "\(steps.count) items are out of order. Grant Layout Access to restore them without moving the pointer."
            return
        }
        for step in steps {
            await reorder.reload()
            if let failure = await reorder.place(step.id, before: step.before) {
                status = failure
                return
            }
        }
    }

    nonisolated static let maxOrderDrags = 8

    /// After a Command-drag: what the bar shows becomes the saved order.
    private func recordObservedOrder() {
        guard let table = positionTable?.read() else { return }
        var order = arrangement.order
        for section in MenuBarSection.allCases {
            order[section] = MenuBarOrderPlanner.observedOrder(table: table, members: Set(members(of: section)))
        }
        arrangement.order = order
    }

    // MARK: Groups

    private func saveGroups(_ next: [MenuBarGroup]) {
        arrangement.groups = next
        groups = next
        onGroupsChanged()
    }

    func addGroup(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        saveGroups(groups + [MenuBarGroup(name: trimmed)])
    }

    func renameGroup(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        saveGroups(groups.map { var group = $0; if group.id == id { group.name = trimmed }; return group })
    }

    func removeGroup(_ id: UUID) { saveGroups(groups.filter { $0.id != id }) }

    func setGroupIcon(_ id: UUID, shown: Bool) {
        saveGroups(groups.map { var group = $0; if group.id == id { group.showsIcon = shown }; return group })
    }

    /// An app belongs to at most one group, so the bar lists it once.
    func setGroup(_ id: UUID?, forItem itemID: String) {
        let bundle = Self.bundle(of: itemID)
        saveGroups(groups.map { group in
            var next = group
            next.bundles.removeAll { $0 == bundle }
            if group.id == id { next.bundles.append(bundle) }
            return next
        })
    }

    func groupID(forItem itemID: String) -> UUID? {
        let bundle = Self.bundle(of: itemID)
        return groups.first { $0.bundles.contains(bundle) }?.id
    }

    // MARK: Profiles

    private func saveProfiles(_ next: [MenuBarProfile]) {
        arrangement.profiles = next
        profiles = next
        registerProfileHotKeys()
    }

    private func snapshot(into profile: inout MenuBarProfile) {
        profile.assignments = store.assignments.mapValues(\.rawValue)
        profile.order = Dictionary(uniqueKeysWithValues: arrangement.order.map { ($0.key.rawValue, $0.value) })
        profile.groups = groups
        profile.alwaysHidden = shelf.alwaysHiddenEnabled
    }

    @discardableResult
    func saveNewProfile(named name: String) -> MenuBarProfile? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var profile = MenuBarProfile(name: trimmed)
        snapshot(into: &profile)
        saveProfiles(profiles + [profile])
        arrangement.activeProfileID = profile.id
        activeProfileID = profile.id
        return profile
    }

    func updateActiveProfile() {
        guard let activeProfileID else { return }
        saveProfiles(profiles.map { profile in
            guard profile.id == activeProfileID else { return profile }
            var next = profile
            snapshot(into: &next)
            return next
        })
        status = "Profile saved."
    }

    func deleteProfile(_ id: UUID) {
        saveProfiles(profiles.filter { $0.id != id })
        if activeProfileID == id {
            activeProfileID = nil
            arrangement.activeProfileID = nil
        }
    }

    func setProfileHotkey(_ id: UUID, chord: HotkeyChord?) {
        saveProfiles(profiles.map { var profile = $0; if profile.id == id { profile.hotkey = chord }; return profile })
    }

    /// Follows the displays connected right now.
    func setProfileMatchesDisplays(_ id: UUID, matches: Bool) {
        let key = matches ? MenuBarDisplaySet.current : nil
        saveProfiles(profiles.map { profile in
            var next = profile
            if profile.id == id { next.displayKey = key } else if matches, profile.displayKey == key { next.displayKey = nil }
            return next
        })
    }

    func applyProfile(_ id: UUID) {
        guard isActive, let profile = profiles.first(where: { $0.id == id }) else { return }
        store.replaceAll(profile.assignments.compactMapValues(MenuBarSection.init(rawValue:)))
        var order: [MenuBarSection: [String]] = [:]
        for (key, value) in profile.order { if let section = MenuBarSection(rawValue: key) { order[section] = value } }
        arrangement.order = order
        arrangement.activeProfileID = id
        activeProfileID = id
        saveGroups(profile.groups)
        if shelf.alwaysHiddenEnabled != profile.alwaysHidden {
            shelf.setAlwaysHidden(profile.alwaysHidden)
            persistAlwaysHidden?(profile.alwaysHidden)
            syncShelfState()
        }
        shelf.membershipDidChange()
        writeOrderToTable()
        rebuild()
        if shelf.hidesByMembership {
            status = "Using profile \(profile.name)."
        } else {
            Task { [weak self] in
                guard let self else { return }
                _ = await self.apply(onlySaved: true)
            }
        }
    }

    /// A display was attached or removed.
    func displaysChanged() {
        keepControlAtEnd()
        let current = MenuBarDisplaySet.current
        guard let match = MenuBarProfilePlan.match(profiles: profiles, displays: current, active: activeProfileID) else { return }
        applyProfile(match)
    }

    private func registerProfileHotKeys() {
        guard isActive else { return }
        profileHotKeys = profiles.compactMap { profile in
            guard let chord = profile.hotkey else { return nil }
            return HotKey(chord: chord, name: "Menu bar profile \(chord.displayString)") { [weak self, id = profile.id] in
                MainActor.assumeIsolated { self?.applyProfile(id) }
            }
        }
    }

    /// Rows for the control's menu.
    func profileMenuItems() -> [NSMenuItem] {
        guard !profiles.isEmpty else { return [] }
        let parent = NSMenuItem(title: "Profile", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        for profile in profiles {
            let item = NSMenuItem(title: profile.name, action: #selector(MenuBarMenuAction.run), keyEquivalent: "")
            let action = MenuBarMenuAction { [weak self, id = profile.id] in self?.applyProfile(id) }
            item.target = action
            item.representedObject = action
            item.state = profile.id == activeProfileID ? .on : .off
            menu.addItem(item)
        }
        parent.submenu = menu
        return [parent]
    }

    /// Every listed item of the same app, and at least the one given.
    private func assignApp(of id: String, to section: MenuBarSection) {
        let bundle = Self.bundle(of: id)
        var ids = Set(rows.filter { Self.bundle(of: $0.id) == bundle }.map(\.id))
        ids.formUnion(store.assignments.keys.filter { Self.bundle(of: $0) == bundle })
        ids.insert(id)
        for one in ids { store.set(section, for: one) }
    }

    nonisolated static func bundle(of id: String) -> String {
        id.split(separator: ":", maxSplits: 1).first.map { String($0).lowercased() } ?? id
    }

    /// Saves a section for a bundle that has no listed row yet.
    func assignBundle(_ bundle: String, to section: MenuBarSection) {
        store.set(section, for: "\(bundle):#0")
        if isActive { rebuild() }
    }

    // MARK: Command-drag on the menu bar

    /// How long macOS takes to settle positions after a drop.
    nonisolated static let dragSettle: Duration = .milliseconds(1500)

    private func watchCommandDrags() {
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let type = event.type
            let command = event.modifierFlags.contains(.command)
            MainActor.assumeIsolated {
                switch type {
                case .leftMouseDown: self?.commandPress(command: command)
                case .leftMouseDragged: self?.commandDragged()
                default: self?.commandRelease()
                }
            }
        }
    }

    /// A Command-press on another app's item. The owner comes from the bar's
    /// own list, because a hit test can answer with MenuBarAgent.
    private func commandPress(command: Bool) {
        pressedBundle = nil
        dragRevealed = false
        dragRestore?.cancel()
        guard command, !isBusy, !reorder.isBusy else { return }
        let point = NSEvent.mouseLocation
        guard let screen = DockScreen.screen(containing: point), point.y >= screen.visibleFrame.maxY else { return }
        guard let items = MenuBarDrawnOwners.ownedItems(), let owner = MenuBarDragRules.owner(atX: point.x, items: items),
              owner != getpid(),
              let bundle = NSRunningApplication(processIdentifier: owner)?.bundleIdentifier?.lowercased(),
              !bundle.hasPrefix("com.apple.") else { return }
        pressedBundle = bundle
    }

    /// Opens every section once the item really moves, so it can be dropped into any of them.
    private func commandDragged() {
        guard pressedBundle != nil, !dragRevealed else { return }
        dragRevealed = true
        hideAfterDrag = shelf.mode == .hidden
        if shelf.alwaysHiddenEnabled {
            shelf.showAlwaysHidden()
        } else if shelf.mode == .hidden {
            shelf.reveal()
        }
    }

    private func commandRelease() {
        guard let bundle = pressedBundle else { return }
        pressedBundle = nil
        guard dragRevealed else { return }
        dragRevealed = false
        adoptTask?.cancel()
        adoptTask = Task { [weak self] in
            try? await Task.sleep(for: Self.dragSettle)
            guard !Task.isCancelled else { return }
            await self?.adoptDrag(of: bundle)
        }
    }

    /// Reads where the item landed against the dividers and adopts that
    /// section. Moves nothing.
    private func adoptDrag(of bundle: String) async {
        defer {
            keepControlAtEnd()
            if isEditing { rereadSoon() }
            if shelf.alwaysHiddenShown, !isEditing { shelf.closeAfterLayout() }
            if hideAfterDrag, !isEditing {
                hideAfterDrag = false
                shelf.hide()
            }
        }
        guard let pid = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier?.lowercased() == bundle })?.livePID,
              let bars = shelf.barFrames() else { return }
        let items = await Task.detached(priority: .utility) { MenuBarDrawnOwners.ownedItems() }.value
        let frames = items?.filter { $0.pid == pid }.map(\.frame) ?? []
        let saved = store.assignments.first { Self.bundle(of: $0.key) == bundle }?.value ?? .visible
        guard let section = MenuBarDragRules.landingSection(frames: frames, bars: bars, saved: saved), section != saved else {
            recordObservedOrder()
            return
        }
        let ids = rows.filter { Self.bundle(of: $0.id) == bundle }.map(\.id)
        let storedIDs = store.assignments.keys.filter { Self.bundle(of: $0) == bundle }
        for id in Set(ids).union(storedIDs) { store.set(section, for: id) }
        if ids.isEmpty && storedIDs.isEmpty { store.set(section, for: "\(bundle):#0") }
        recordObservedOrder()
        shelf.membershipDidChange()
        if isActive { rebuild() }
    }

    private func marker(_ marker: MenuBarLayoutPlanner.Marker) -> () -> ClosedRange<Double>? {
        let shelf = shelf
        return {
            guard let now = shelf.barFrames() else { return nil }
            return marker == .separator ? now.separator : now.alwaysHiddenSeparator
        }
    }

    /// Moves movable items into their sections, one verified drag at a time.
    /// Shows everything first (a fail-open direction) and leaves it shown.
    /// `onlySaved` leaves alone items you never placed.
    @discardableResult
    func apply(onlySaved: Bool = false) async -> Result<ApplyReport, CommandFailure> {
        if let reason = guardIdle() { return .failure(CommandFailure(reason: reason)) }
        if shelf.hidesByMembership {
            shelf.membershipDidChange()
            return .success(ApplyReport())
        }
        isBusy = true
        defer { isBusy = false }
        let report = await applyLocked(onlySaved: onlySaved)
        if let reason = report.failure, report.moved == 0 { return fail(reason) }
        return .success(report)
    }

    /// Clears every saved choice and Always Hidden, brings each movable item
    /// right of the separator, then puts the MENU-04 saved order back. The
    /// shelf and Reorder stay on; turn the shelf off to remove its separators.
    @discardableResult
    func resetToNative() async -> Result<ApplyReport, CommandFailure> {
        if let reason = guardIdle() { return .failure(CommandFailure(reason: reason)) }
        isBusy = true
        defer { isBusy = false }
        store.reset()
        arrangement.order = [:]
        if shelf.hidesByMembership, positionTable?.restoreBackup() == true { scheduleTableReload() }
        shelf.setAlwaysHidden(false)
        persistAlwaysHidden?(false)
        syncShelfState()
        shelf.membershipDidChange()
        var report = shelf.hidesByMembership ? ApplyReport() : await applyLocked()
        if report.failure == nil, reorder.hasBaseline {
            switch await reorder.restore() {
            case .success(let restored): report.failure = restored.failure
            case .failure(let failure): report.failure = failure.reason
            }
        }
        if let reason = report.failure {
            status = "Reset stopped: \(reason)"
            if report.moved == 0 { return .failure(CommandFailure(reason: reason)) }
        } else {
            status = report.stranded.isEmpty ? "Menu bar layout reset." : "Reset. Not moved: \(report.stranded.joined(separator: " "))"
        }
        return .success(report)
    }

    // MARK: Internals

    private func guardIdle() -> String? {
        if !isActive { return Message.off }
        if isBusy || reorder.isBusy { return Message.busy }
        if !shelf.isRunning { return Message.noShelf }
        if !reorder.isActive { return MenuBarReorderService.Message.off }
        return nil
    }

    private func fail<T>(_ reason: String) -> Result<T, CommandFailure> {
        status = reason
        return .failure(CommandFailure(reason: reason))
    }

    private func syncShelfState() {
        alwaysHiddenOn = shelf.alwaysHiddenEnabled
        if isActive { rebuild() }
    }

    private func applyLocked(onlySaved: Bool = false) async -> ApplyReport {
        var report = ApplyReport()
        shelf.openForLayout()
        defer {
            if !isEditing { finishEditing() }
            rebuild()
        }
        // The bar needs a moment to lay out after the separators collapse.
        try? await Task.sleep(for: settle)
        var budget = max(reorder.rows.count, 1) + 1
        while budget > 0 {
            budget -= 1
            await reorder.reload()
            guard !reorder.accessDenied else { report.failure = Message.denied; break }
            guard let bars = shelf.barFrames() else { report.failure = Message.noBars; break }
            let saved = store.assignments
            let entries = reorder.rows
                .filter { !onlySaved || saved[$0.id] != nil }
                .map { (slot: $0.slot, movable: $0.support.isMovable) }
            let moves = MenuBarLayoutPlanner.pending(slots: entries, bars: bars, saved: saved)
            guard let next = moves.first, let slot = reorder.rows.first(where: { $0.id == next.id })?.slot else {
                report.stranded = strandedReasons(bars: bars)
                break
            }
            if let reason = await reorder.place(slot, side: next.side, marker: marker(next.marker)) {
                report.failure = reason
                break
            }
            report.moved += 1
        }
        if report.failure == nil, budget == 0 { report.failure = "Stopped after the most moves it should need. Some items may be out of place." }
        status = describe(report)
        return report
    }

    private func describe(_ report: ApplyReport) -> String {
        if let reason = report.failure { return report.moved == 0 ? reason : "Stopped after \(report.moved) move\(report.moved == 1 ? "" : "s"): \(reason)" }
        var text = report.moved == 0 ? "Everything is already in its section." : "Moved \(report.moved) item\(report.moved == 1 ? "" : "s")."
        if !report.stranded.isEmpty { text += " Not moved: \(report.stranded.joined(separator: " "))" }
        return text
    }

    /// Items outside their section that Portside left alone, each with why.
    private func strandedReasons(bars: MenuBarBars) -> [String] {
        let saved = store.assignments
        let alwaysHiddenOn = bars.alwaysHiddenSeparator != nil
        return reorder.rows.compactMap { row in
            guard !row.support.isMovable, case .unsupported(let reason) = row.support,
                  let now = MenuBarLayoutPlanner.section(of: row.slot, bars: bars),
                  now != MenuBarLayoutPlanner.effective(saved[row.id], alwaysHiddenOn: alwaysHiddenOn) else { return nil }
            return "\(row.slot.item.displayTitle) (\(reason))"
        }
    }

    /// The bar could be read, so Visible lists exactly what is on it.
    private var knowsDrawn: Bool { reorder.rows.contains { $0.slot.isDrawn != nil } }

    /// Hidden icons have no position to read, so they follow the saved order.
    /// Visible ones are listed where macOS draws them (`rows` arrive that way),
    /// or as `pending` until a change just made can be read back. When the bar
    /// cannot be read, `visibleToo` uses the saved order and what cannot be
    /// placed is last.
    nonisolated static func inSavedOrder(_ rows: [Row], saved: [MenuBarSection: [String]], visibleToo: Bool, own: String, pending: [String]? = nil, isRead: Bool = false) -> [Row] {
        func rank(_ row: Row) -> Int {
            let bundle = Self.bundle(of: row.id)
            if row.section == .visible {
                if let pending { return pending.firstIndex(of: bundle) ?? Int.max }
                if isRead { return 0 }
                if row.structural != nil || row.slot.item.pid == 0 || bundle == own { return .max }
                if !visibleToo { return 0 }
            }
            return saved[row.section]?.firstIndex(of: bundle) ?? Int.max - 1
        }
        return rows.enumerated().map { (rank($0.element), $0.offset, $0.element) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    private func rebuild() {
        alwaysHiddenOn = shelf.alwaysHiddenEnabled
        accessDenied = reorder.accessDenied
        let bars = shelf.barFrames()
        barsReady = bars != nil
        let saved = store.assignments
        groups = arrangement.groups
        let isRead = knowsDrawn && shelf.hidesByMembership
        let ownBundle = currentBundle.lowercased()
        let table = shelf.hidesByMembership ? positionTable?.read() : nil
        rows = reorder.rows.map { row in
            let probe = MenuBarSlot(item: row.slot.item, minX: row.slot.minX, maxX: row.slot.maxX, midY: row.slot.midY, reachable: true)
            var structural: String?
            if case .unsupported(let reason) = MenuBarLayoutRules.support(for: probe, osMajor: osMajor) { structural = reason }
            if shelf.hidesByMembership {
                let bundle = Self.bundle(of: row.id)
                let missing = row.slot.isDrawn == false && !hiddenAtRead.contains(bundle)
                if MenuBarSystemExtra.isGameOverlay(row.slot.item) {
                    let note = MenuBarSystemExtra.gameOverlayNote
                    return Row(slot: MenuBarSystemExtra.named(row.slot, MenuBarSystemExtra.gameOverlayTitle), support: .unsupported(note), structural: note, saved: nil, current: .visible, byMembership: true, isOffBar: missing)
                }
                if MenuBarSystemExtra.isTimeMachine(row.slot.item) {
                    return Row(slot: MenuBarSystemExtra.named(row.slot, MenuBarSystemExtra.timeMachineTitle), support: .movable, structural: nil, saved: nil, current: .visible, byMembership: true, isOffBar: missing)
                }
                // Apple's others cannot be hidden, but can be placed once macOS
                // has a saved place for them and Portside may change it.
                if MenuBarSystemExtra.staysNote(row.slot.item) != nil, let table, MenuBarOrderPlanner.moduleKey(bundle, table: table) != nil {
                    return Row(slot: row.slot, support: .movable, structural: nil, saved: nil, current: .visible, byMembership: true)
                }
                if row.id == MenuBarSystemExtra.nowPlayingItem.id {
                    return Row(slot: row.slot, support: .unsupported(MenuBarSystemExtra.nowPlayingNote), structural: MenuBarSystemExtra.nowPlayingNote, saved: nil, current: .visible, byMembership: true)
                }
                if bundle.hasPrefix(MenuBarDrawnSlots.extraPrefix) {
                    let note = MenuBarSystemExtra.staysNote(row.slot.item)!
                    return Row(slot: row.slot, support: .unsupported(note), structural: note, saved: nil, current: .visible, byMembership: true)
                }
                if bundle.hasPrefix("apple.") || bundle == ownBundle {
                    return Row(slot: row.slot, support: .movable, structural: nil, saved: saved[row.id], current: saved[row.id], byMembership: true)
                }
                return Row(slot: row.slot, support: row.support, structural: structural, saved: saved[row.id], current: saved[row.id], byMembership: true,
                           isOffBar: missing && (saved[row.id] ?? .visible) == .visible)
            }
            return Row(
                slot: row.slot, support: row.support, structural: structural, saved: saved[row.id],
                current: bars.flatMap { MenuBarLayoutPlanner.section(of: row.slot, bars: $0) }
            )
        }
        if shelf.hidesByMembership {
            // The editor draws the icon that opens the others itself, in its fixed place.
            if let control = controlPlace()?.frame {
                rows.removeAll { Self.bundle(of: $0.id) == ownBundle && $0.slot.isDrawn == true && abs(($0.slot.minX + $0.slot.maxX) / 2 - control.midX) < 12 }
            }
            let listed = Set(rows.map(\.id))
            for apple in MenuBarAssertionPlan.appleItems {
                let item = MenuBarItem(pid: 0, ownerBundleID: apple.bundle, ownerName: apple.title, ordinal: 0, identifier: nil, title: apple.title, canPress: false)
                let slot = MenuBarSlot(item: item, minX: 0, maxX: 0, midY: 0, reachable: true)
                // One that is not on the bar is turned off in System Settings,
                // unless Portside is what hides it.
                guard !listed.contains(slot.id), !isRead || (saved[slot.id] ?? .visible) != .visible || hiddenAtRead.contains(apple.bundle) else { continue }
                rows.append(Row(slot: slot, support: .movable, structural: nil, saved: saved[slot.id], current: saved[slot.id], byMembership: true))
            }
            // The Portside logo. The item source skips Portside's own process.
            let own = MenuBarSlot(item: MenuBarSystemExtra.portsideItem(bundle: currentBundle), minX: 0, maxX: 0, midY: 0, reachable: true)
            if !isRead, !listed.contains(own.id) {
                rows.append(Row(slot: own, support: .movable, structural: nil, saved: saved[own.id], current: saved[own.id], byMembership: true))
            }
            // Listed so you can see why it stays: no known assertion code.
            let playing = MenuBarSlot(item: MenuBarSystemExtra.nowPlayingItem, minX: 0, maxX: 0, midY: 0, reachable: true)
            if !isRead { rows.append(Row(slot: playing, support: .unsupported(MenuBarSystemExtra.nowPlayingNote), structural: MenuBarSystemExtra.nowPlayingNote, saved: nil, current: .visible, byMembership: true)) }
        }
        if shelf.hidesByMembership { rows = Self.inSavedOrder(rows, saved: arrangement.order, visibleToo: isBusy || table != nil, own: ownBundle, pending: pendingVisible.flatMap { isRead ? $0 : nil }, isRead: isRead) }
        let present = Set(rows.map(\.id))
        missing = saved.keys.filter { !present.contains($0) && !$0.hasPrefix("apple.") }.sorted()
        if let bars, !shelf.hidesByMembership {
            let entries = reorder.rows.map { (slot: $0.slot, movable: $0.support.isMovable) }
            pendingCount = MenuBarLayoutPlanner.pending(slots: entries, bars: bars, saved: saved).count
            driftCount = MenuBarLayoutPlanner.pending(slots: entries.filter { saved[$0.slot.id] != nil }, bars: bars, saved: saved).count
        } else {
            pendingCount = 0
            driftCount = 0
        }
    }
}

/// Time Machine's menu extra. macOS never hides it with the assertion, but
/// it has an entry in the position table, so it can be reordered. Pure.
enum MenuBarSystemExtra {
    static let timeMachineTitle = "Time Machine"
    static let timeMachineSymbol = "clock.arrow.circlepath"
    static let neverHidden = "macOS never hides Time Machine. Drag it within Visible to reorder it."
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!

    /// Pictures for Apple's items that Portside lists but cannot hide.
    static func symbol(for bundle: String?) -> String {
        let bundle = bundle?.lowercased() ?? ""
        if let known = MenuBarAssertionPlan.appleItems.first(where: { $0.bundle == bundle }) { return known.symbol }
        let symbols = [("focus", "moon.fill"), ("user", "person.crop.circle"), ("accessibility", "accessibility"), ("airdrop", "airdrop"), ("siri", "mic.circle"),
                       ("textinput", "keyboard"), ("stagemanager", "squares.leading.rectangle"), ("timemachine", timeMachineSymbol), ("vpn", "network")]
        return symbols.first { bundle.contains($0.0) }?.1 ?? "square.dashed"
    }

    static func stillShown(_ names: [String]) -> String {
        "macOS is still showing \(ListFormatter.localizedString(byJoining: names)) in the menu bar, even though \(names.count == 1 ? "it is" : "they are") hidden here."
    }

    static func cannotHide(_ names: [String]) -> String {
        "macOS won't hide \(ListFormatter.localizedString(byJoining: names)). You can turn \(names.count == 1 ? "it" : "them") off in System Settings."
    }

    /// For Apple's icons that no app can hide, nil for any other.
    static func staysNote(_ item: MenuBarItem) -> String? {
        if item.id == nowPlayingItem.id { return nowPlayingNote }
        return item.ownerBundleID?.lowercased().hasPrefix(MenuBarDrawnSlots.extraPrefix) == true ? cannotHide([item.displayTitle]) : nil
    }

    /// SystemUIServer reports no title for this item; its other one is Siri.
    static func isTimeMachine(_ item: MenuBarItem) -> Bool {
        item.ownerBundleID?.lowercased() == "com.apple.systemuiserver" && (item.title.isEmpty || item.title == timeMachineTitle)
    }

    static let nowPlayingTitle = "Now Playing"
    static let nowPlayingNote = "Portside can't hide Now Playing yet. Right-click it in the menu bar and choose Don't Show in Menu Bar, or change it in System Settings."
    /// Stands in for Control Center's Now Playing item, which the fixed list
    /// of Apple items has no assertion code for.
    static let nowPlayingItem = MenuBarItem(pid: 0, ownerBundleID: "com.apple.controlcenter", ownerName: nowPlayingTitle, ordinal: 0, identifier: "NowPlaying", title: nowPlayingTitle, canPress: false)

    /// Portside's own icon, as a row of the layout editor.
    static func portsideItem(bundle: String) -> MenuBarItem {
        MenuBarItem(pid: getpid(), ownerBundleID: bundle.lowercased(), ownerName: "Portside", ordinal: 0, identifier: nil, title: "Portside", canPress: false)
    }

    static let portsideStaysNote = "Portside stays in the menu bar so you can always get your icons back. To remove its logo, turn off Show the Portside menu in Look."

    static let controlStaysNote = "Portside's menu bar icon always stays at the left end."

    /// macOS shows this one while a game runs. It has no bundle identifier.
    static let gameOverlayTitle = "Game Overlay"
    static let gameOverlayNote = "macOS shows Game Overlay while a game is running, and decides where it goes."
    static func isGameOverlay(_ item: MenuBarItem) -> Bool { item.ownerBundleID == nil && item.ownerName == "GamePolicyAgent" }

    static func named(_ slot: MenuBarSlot, _ title: String = timeMachineTitle) -> MenuBarSlot {
        let item = slot.item
        let titled = MenuBarItem(pid: item.pid, ownerBundleID: item.ownerBundleID, ownerName: item.ownerName, ordinal: item.ordinal, identifier: item.identifier, title: title, canPress: item.canPress)
        return MenuBarSlot(item: titled, minX: slot.minX, maxX: slot.maxX, midY: slot.midY, reachable: slot.reachable)
    }
}

/// The optional `menuBarLayout` module (P2-MENU-05). Off by default, held off
/// by restricted mode, needs Accessibility, and runs only while the Menu Bar
/// Shelf and Menu Bar Reorder are on, because it uses their separators and
/// their verified moves. Turning it off collapses Always Hidden.
@MainActor
final class MenuBarLayoutModule: PortsideModule {
    static let moduleID = ModuleID("menuBarLayout")!
    static let applyCommand = CommandID("menuBarLayout.apply")!
    static let resetCommand = CommandID("menuBarLayout.reset")!

    let id = MenuBarLayoutModule.moduleID
    let title = "Menu Bar Layout (experimental)"
    let summary = "Sorts menu bar items into Visible, Hidden and Always Hidden from Settings, using the Menu Bar Shelf's separators and Menu Bar Reorder's verified Command-drags. Drag an item in Settings and it moves right away; the pointer moves for a moment. Items that cannot be moved reliably (system items, hidden or notch-clipped items) stay put, with the reason shown. Reset to Native undoes it. Needs Accessibility, the Menu Bar Shelf and Menu Bar Reorder."
    let fallback = "Your menu bar stays as it is. The shelf still hides everything left of its separator."
    let dependencies: [ModuleDependency] = [
        .permission(.accessibility), .module(MenuBarShelfModule.moduleID), .module(MenuBarReorderModule.moduleID),
    ]

    let service: MenuBarLayoutService

    init(service: MenuBarLayoutService) {
        self.service = service
    }

    func commands() -> [CommandDescriptor] {
        [
            CommandDescriptor(
                id: Self.applyCommand,
                title: "Apply Menu Bar Layout",
                keywords: ["sections", "hidden", "visible", "menu extra", "bartender"],
                symbolName: "rectangle.3.group",
                unavailableReason: { [service] in service.unavailableReason },
                requiredPermissions: [.accessibility],
                handler: { [service] _ in
                    switch await service.apply() {
                    case .success: return .success(service.status)
                    case .failure(let failure): return .failure(failure)
                    }
                }
            ),
            CommandDescriptor(
                id: Self.resetCommand,
                title: "Reset Menu Bar to Native",
                keywords: ["sections", "original", "restore", "menu extra"],
                symbolName: "arrow.uturn.backward.circle",
                unavailableReason: { [service] in service.unavailableReason },
                requiredPermissions: [.accessibility],
                handler: { [service] _ in
                    switch await service.resetToNative() {
                    case .success: return .success(service.status)
                    case .failure(let failure): return .failure(failure)
                    }
                }
            ),
        ]
    }

    func start(_ context: ModuleContext) throws {
        service.activate()
        let screens = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [service] _ in
            MainActor.assumeIsolated { service.displaysChanged() }
        }
        context.onStop { [service] in
            NotificationCenter.default.removeObserver(screens)
            MainActor.assumeIsolated { service.deactivate() }
        }
    }
}
