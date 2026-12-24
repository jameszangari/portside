import AppKit
import SwiftUI

/// Where the bar goes along the top of a display. Pure.
struct MenuBarBarPlacement {
    var location = MenuBarBarLocation.icon
    var pointer = NSPoint.zero
    var pointerOnEmptyBar = false

    /// Otherwise the bar opens on the display under the pointer.
    var usesAnchorDisplay: Bool {
        location == .icon || (location == .dynamic && !pointerOnEmptyBar)
    }

    func x(width: CGFloat, visible: NSRect, anchor: NSRect?) -> CGFloat {
        let margin: CGFloat = 8
        let centered = (anchor?.midX ?? visible.maxX) - width / 2
        let underPointer = pointer.x - width / 2
        let wanted: CGFloat
        switch location {
        case .dynamic: wanted = pointerOnEmptyBar ? underPointer : centered
        case .pointer: wanted = underPointer
        case .icon: wanted = centered
        case .left: wanted = visible.minX + margin
        case .right: wanted = visible.maxX - width - margin
        }
        return max(visible.minX + margin, min(wanted, visible.maxX - width - margin))
    }
}

/// Slots of one row of icons, wrapped to the display's width. Pure.
struct MenuBarBarGrid: Equatable {
    var count: Int
    var perLine: Int
    var iconSize: CGFloat

    var tile: CGFloat { iconSize + 10 }
    var step: CGFloat { tile + 2 }
    var columns: Int { min(max(perLine, 1), max(count, 1)) }
    var lines: Int { max((count + columns - 1) / columns, 1) }
    var size: CGSize { CGSize(width: CGFloat(columns) * step - 2, height: CGFloat(lines) * step - 2) }

    func origin(_ index: Int) -> CGPoint {
        CGPoint(x: CGFloat(index % columns) * step, y: CGFloat(index / columns) * step)
    }

    /// The slot under an icon whose top-left corner is at `origin`.
    func index(at origin: CGPoint) -> Int {
        let column = min(max(Int((origin.x / step).rounded()), 0), columns - 1)
        let line = min(max(Int((origin.y / step).rounded()), 0), lines - 1)
        return min(line * columns + column, max(count - 1, 0))
    }

    /// How many icons fit across a display.
    static func perLine(width: CGFloat, iconSize: CGFloat) -> Int {
        max(Int((width - 40) / (iconSize + 12)), 1)
    }
}

/// Moving through the icons with the keyboard. Pure.
enum MenuBarBarKeys {
    static func move(_ key: Int, from index: Int?, count: Int, columns: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let index else { return key == 123 || key == 126 ? count - 1 : 0 }
        switch key {
        case 123: return (index + count - 1) % count
        case 124, 48: return (index + 1) % count
        case 125: return min(index + columns, count - 1)
        case 126: return max(index - columns, 0)
        default: return index
        }
    }

    /// The first name starting with what was typed, else containing it.
    static func match(_ typed: String, names: [String]) -> Int? {
        guard !typed.isEmpty else { return nil }
        return names.firstIndex { $0.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
            ?? names.firstIndex { $0.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

/// The Portside Bar: hidden items as rows of icons under the menu bar, one row
/// per named group plus the rest. Opens instead of a reveal when chosen in
/// Settings, when macOS has run out of room, or from a group's own icon.
@MainActor
final class MenuBarOverflowPanel {
    struct Entry: Identifiable {
        let item: MenuBarItem
        let bundle: String
        let icon: NSImage?
        var menuBarOnly = false
        var id: String { item.id }
    }

    /// How the bar draws. A nil `dock` is the system material.
    struct Look {
        var dock: DockLook?
        var cornerRadius: CGFloat = 10
        var iconSize: CGFloat = 22
    }

    struct Row: Identifiable {
        let title: String?
        var group: UUID?
        var entries: [Entry]
        var id: String { group?.uuidString ?? "" }
    }

    /// Portside's own menu is up, so nothing may hide the bar under it.
    static private(set) var ownMenuIsUp = false
    /// The open bar's frame, so a pointer on it counts as on the menu bar.
    static private(set) var shownFrame: NSRect?

    final class Model: ObservableObject {
        struct Drag: Equatable {
            var id: String
            /// Where the icon's corner started, and how far it has moved.
            var start: CGPoint
            var offset: CGSize
        }

        @Published var rows: [Row] = []
        @Published var perLine = 40
        /// Apps found this session to open only from the real menu bar.
        @Published var learned = Set<String>()
        @Published var hovered: String?
        /// The keyboard's place, nil until the keyboard is used.
        @Published var selected: String?
        /// Its menu is up, or its app is still answering.
        @Published var opening: String?
        @Published var drag: Drag?
        var canReorder = false
        fileprivate var views: [String: WeakIconView] = [:]

        func isDimmed(_ entry: Entry) -> Bool { entry.menuBarOnly || learned.contains(entry.bundle) }
        func grid(_ row: Row, iconSize: CGFloat) -> MenuBarBarGrid { MenuBarBarGrid(count: row.entries.count, perLine: perLine, iconSize: iconSize) }
    }

    fileprivate final class WeakIconView {
        weak var view: MenuBarBarIconView?
        init(_ view: MenuBarBarIconView) { self.view = view }
    }

    private final class Panel: NSPanel {
        var takesKeyboard = false
        override var canBecomeKey: Bool { takesKeyboard }
    }

    private let model = Model()
    private let label = MenuBarBarLabel()
    private var panel: Panel?
    private var monitors: [Any] = []
    private var onDismiss: (@MainActor () -> Void)?
    private var onReorder: (@MainActor ([String], UUID?) -> Void)?
    private var onOpen: ((Entry, NSView) -> Void)?
    private var look = Look()
    private var typed = ""
    private var typedAt: TimeInterval = 0
    /// Rows that arrived while an icon was being dragged or a menu was up.
    private var waiting: [Row]?

    func markMenuBarOnly(_ bundle: String) { model.learned.insert(bundle) }

    var isShown: Bool { panel != nil }

    func show(
        _ rows: [Row],
        at placement: MenuBarBarPlacement = MenuBarBarPlacement(),
        look: Look = Look(),
        below anchor: NSRect?,
        takesKeyboard: Bool = false,
        ignoresOutsideClick: @escaping @MainActor (NSPoint) -> Bool = { _ in false },
        onDismiss: (@MainActor () -> Void)? = nil,
        onReorder: (@MainActor ([String], UUID?) -> Void)? = nil,
        onSecondary: @escaping (Entry, NSView) -> Void = { _, _ in },
        onOpen: @escaping (Entry, NSView) -> Void
    ) {
        close(animated: false)
        self.onDismiss = onDismiss
        self.onReorder = onReorder
        self.onOpen = onOpen
        self.look = look
        let anchorScreen = anchor.flatMap { rect in NSScreen.screens.first { $0.frame.intersects(rect) } }
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(placement.pointer) }
        let screen = (placement.usesAnchorDisplay ? anchorScreen : pointerScreen) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        model.learned = []
        model.views = [:]
        model.canReorder = onReorder != nil
        model.perLine = MenuBarBarGrid.perLine(width: visible.width, iconSize: look.iconSize)
        model.rows = rows
        model.selected = takesKeyboard ? rows.first?.entries.first?.id : nil

        let content = MenuBarOverflowContent(
            model: model, look: look, onOpen: onOpen, onSecondary: onSecondary,
            onHover: { [weak self] entry, view in self?.hover(entry, view) },
            onDrag: { [weak self] entry, phase in self?.dragged(entry, phase) }
        )
        let view = MenuBarBarHost(rootView: content)
        view.originX = { width in placement.x(width: width, visible: visible, anchor: anchor) }
        let size = view.fittingSize
        let made = Panel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        made.takesKeyboard = takesKeyboard
        made.isFloatingPanel = true
        made.level = .statusBar
        made.backgroundColor = .clear
        made.isOpaque = false
        made.hasShadow = true
        made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        made.contentView = view
        let frame = NSRect(x: placement.x(width: size.width, visible: visible, anchor: anchor), y: visible.maxY - size.height - 6, width: size.width, height: size.height)
        view.top = frame.maxY
        panel = made
        Self.shownFrame = frame
        appear(made, at: frame)
        if takesKeyboard { made.makeKey() }
        watch(made, ignoresOutsideClick: ignoresOutsideClick)
    }

    /// New contents for the open bar. Never moves icons under a drag or a menu.
    func update(_ rows: [Row]) {
        guard isShown else { return }
        guard model.drag == nil, !Self.ownMenuIsUp else {
            waiting = rows
            return
        }
        waiting = nil
        guard rows.map(\.id) != model.rows.map(\.id) || rows.map({ $0.entries.map(\.id) }) != model.rows.map({ $0.entries.map(\.id) }) else { return }
        withAnimation(Self.reducesMotion ? nil : .snappy(duration: 0.2)) { model.rows = rows }
        let ids = Set(rows.flatMap(\.entries).map(\.id))
        if let selected = model.selected, !ids.contains(selected) { model.selected = nil }
        if let hovered = model.hovered, !ids.contains(hovered) { model.hovered = nil; label.hide() }
    }

    func setOpening(_ id: String?) { model.opening = id }

    /// A native menu hanging from an icon. True when something was chosen.
    @discardableResult
    func popUp(_ menu: NSMenu, from view: NSView) -> Bool {
        label.hide()
        Self.ownMenuIsUp = true
        let y = view.isFlipped ? view.bounds.maxY + 4 : view.bounds.minY - 4
        let chosen = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: view)
        Self.ownMenuIsUp = false
        // The pointer moved without the icons hearing about it.
        for icon in model.views.values { icon.view?.checkHover() }
        if let waiting { update(waiting) }
        return chosen
    }

    /// Closes because the user is done with it, and says so.
    func dismiss() {
        let report = onDismiss
        close()
        report?()
    }

    func close(animated: Bool = true) {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        label.hide()
        onDismiss = nil
        onReorder = nil
        onOpen = nil
        waiting = nil
        typed = ""
        model.hovered = nil
        model.selected = nil
        model.opening = nil
        model.drag = nil
        Self.shownFrame = nil
        guard let closing = panel else { return }
        panel = nil
        closing.ignoresMouseEvents = true
        guard animated else {
            closing.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            closing.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { closing.orderOut(nil) }
        }
    }

    // MARK: Showing

    private static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Drops out of the menu bar while fading in.
    private func appear(_ made: Panel, at frame: NSRect) {
        made.setFrame(Self.reducesMotion ? frame : frame.offsetBy(dx: 0, dy: 8), display: true)
        made.alphaValue = 0
        made.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            made.animator().alphaValue = 1
            made.animator().setFrame(frame, display: true)
        }
    }

    private func watch(_ made: Panel, ignoresOutsideClick: @escaping @MainActor (NSPoint) -> Bool) {
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard !ignoresOutsideClick(NSEvent.mouseLocation) else { return }
                self?.dismiss()
            }
        }) { monitors.append(outside) }
        if let escape = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.dismiss() }
        }) { monitors.append(escape) }
        // Global monitors skip Portside's own events, so with Settings in
        // front a click or Esc would not reach the ones above.
        if let own = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown], handler: { [weak self, weak made] event in
            guard let self, let made else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.dismiss()
                    return made.isKeyWindow ? nil : event
                }
                return made.isKeyWindow && self.keyDown(event) ? nil : event
            }
            if event.window !== made, !ignoresOutsideClick(NSEvent.mouseLocation) { self.dismiss() }
            return event
        }) { monitors.append(own) }
    }

    // MARK: Keyboard

    /// Arrows and Tab move, Return and Space open, letters jump to a name.
    private func keyDown(_ event: NSEvent) -> Bool {
        let entries = model.rows.flatMap(\.entries)
        let current = model.selected.flatMap { id in entries.firstIndex { $0.id == id } }
        let key = Int(event.keyCode)
        switch key {
        case 36, 76, 49:
            guard let current, let view = model.views[entries[current].id]?.view else { return true }
            onOpen?(entries[current], view)
        case 48, 123...126:
            let columns = model.rows.first.map { model.grid($0, iconSize: look.iconSize).columns } ?? 1
            select(MenuBarBarKeys.move(key, from: current, count: entries.count, columns: columns), in: entries)
        default:
            guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                  let text = event.charactersIgnoringModifiers, text.rangeOfCharacter(from: .alphanumerics) != nil else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            typed = now - typedAt < 1 ? typed + text : text
            typedAt = now
            select(MenuBarBarKeys.match(typed, names: entries.map(MenuBarBarCaption.name(for:))), in: entries)
        }
        return true
    }

    private func select(_ index: Int?, in entries: [Entry]) {
        guard let index else { return }
        let entry = entries[index]
        model.selected = entry.id
        if let view = model.views[entry.id]?.view { showLabel(entry, view, wait: false) }
    }

    // MARK: Pointer

    private func hover(_ entry: Entry?, _ view: NSView) {
        guard model.drag == nil else { return }
        model.hovered = entry?.id
        guard let entry else {
            label.hide(after: 0.12)
            return
        }
        model.selected = nil
        showLabel(entry, view, wait: true)
    }

    private func showLabel(_ entry: Entry, _ view: NSView, wait: Bool) {
        guard let window = view.window, !Self.ownMenuIsUp else { return }
        let icon = window.convertToScreen(view.convert(view.bounds, to: nil))
        label.show(MenuBarBarCaption.attributed(for: entry, dimmed: model.isDimmed(entry)), under: icon, bar: Self.shownFrame ?? window.frame, wait: wait)
    }

    private func dragged(_ entry: Entry, _ phase: MenuBarBarIconView.DragPhase) {
        guard let row = model.rows.firstIndex(where: { $0.entries.contains { $0.id == entry.id } }),
              let index = model.rows[row].entries.firstIndex(where: { $0.id == entry.id }) else { return }
        let grid = model.grid(model.rows[row], iconSize: look.iconSize)
        switch phase {
        case .began:
            label.hide()
            model.hovered = nil
            model.drag = .init(id: entry.id, start: grid.origin(index), offset: .zero)
        case .moved(let offset):
            guard var drag = model.drag else { return }
            drag.offset = offset
            model.drag = drag
            let target = grid.index(at: CGPoint(x: drag.start.x + offset.width, y: drag.start.y + offset.height))
            guard target != index else { return }
            let moved = model.rows[row].entries.remove(at: index)
            model.rows[row].entries.insert(moved, at: target)
        case .ended:
            guard model.drag != nil else { return }
            withAnimation(Self.reducesMotion ? nil : .snappy(duration: 0.18)) { model.drag = nil }
            onReorder?(MenuBarSavedOrder.sorted(model.rows[row].entries.map(\.bundle), saved: []), model.rows[row].group)
            if let waiting { update(waiting) }
        }
    }
}

/// Keeps the panel as big as its content, growing down from a fixed top edge.
private final class MenuBarBarHost: NSHostingView<MenuBarOverflowContent> {
    var originX: ((CGFloat) -> CGFloat)?
    var top: CGFloat = 0

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in self?.fitWindow() }
    }

    private func fitWindow() {
        guard let window, window.alphaValue == 1 else { return }
        let size = fittingSize
        // SwiftUI may already have resized the window, but from its left edge.
        let frame = NSRect(x: originX?(size.width) ?? window.frame.minX, y: top - size.height, width: size.width, height: size.height)
        guard frame != window.frame else { return }
        window.setFrame(frame, display: true)
        window.invalidateShadow()
        MenuBarOverflowPanel.barResized(to: frame)
    }
}

#if DEBUG
extension MenuBarOverflowPanel {
    /// Screenshots: `PORTSIDE_BAR_DEMO=1` shows the bar with the running apps'
    /// icons, the third one hovered. Clicking them does nothing.
    static let demo = MenuBarOverflowPanel()

    func showDemo(look: Look) {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.prefix(14)
        let entries = apps.enumerated().map { index, app in
            let name = app.localizedName ?? "App"
            let item = MenuBarItem(pid: app.processIdentifier, ownerBundleID: app.bundleIdentifier, ownerName: name, ordinal: index, identifier: nil, title: name, canPress: true)
            return Entry(item: item, bundle: app.bundleIdentifier ?? name, icon: app.icon, menuBarOnly: index == 5)
        }
        show([Row(title: nil, entries: Array(entries))], look: look, below: nil, onReorder: { _, _ in }) { _, _ in }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            guard entries.count > 2, let view = model.views[entries[2].id]?.view else { return }
            view.isLit = true
            showLabel(entries[2], view, wait: false)
        }
    }
}
#endif

extension MenuBarOverflowPanel {
    fileprivate static func barResized(to frame: NSRect) { if shownFrame != nil { shownFrame = frame } }
}

/// The name under a hovered icon, in a window of its own so the bar itself
/// never changes size.
@MainActor
private final class MenuBarBarLabel {
    private struct Bubble: View {
        let text: AttributedString

        var body: some View {
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 260)
                .fixedSize()
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    private var panel: NSPanel?
    private var pending: Task<Void, Never>?

    /// The first label waits a moment; moving along the icons it follows at once.
    func show(_ text: AttributedString, under icon: NSRect, bar: NSRect, wait: Bool) {
        pending?.cancel()
        guard wait, panel == nil else {
            place(text, under: icon, bar: bar)
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.place(text, under: icon, bar: bar)
        }
    }

    func hide(after delay: TimeInterval = 0) {
        pending?.cancel()
        guard delay > 0 else {
            panel?.orderOut(nil)
            panel = nil
            return
        }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func place(_ text: AttributedString, under icon: NSRect, bar: NSRect) {
        let view = NSHostingView(rootView: Bubble(text: text))
        let size = view.fittingSize
        let shown = panel ?? {
            let made = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            made.isFloatingPanel = true
            made.level = .statusBar
            made.backgroundColor = .clear
            made.isOpaque = false
            made.hasShadow = true
            made.ignoresMouseEvents = true
            made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            return made
        }()
        shown.contentView = view
        let screen = NSScreen.screens.first { $0.frame.intersects(bar) }?.visibleFrame ?? bar
        let x = max(screen.minX + 4, min(icon.midX - size.width / 2, screen.maxX - size.width - 4))
        shown.setFrame(NSRect(x: x, y: bar.minY - size.height - 5, width: size.width, height: size.height), display: true)
        shown.invalidateShadow()
        shown.orderFrontRegardless()
        panel = shown
    }
}

/// One icon. Follows the mouse itself, because a click, a drag and a press
/// that slides off must be told apart in a panel that is never active.
final class MenuBarBarIconView: NSButton {
    enum DragPhase {
        case began, ended
        /// From where the press began; y grows down.
        case moved(CGSize)
    }

    var onOpen: ((NSView) -> Void)?
    var onSecondary: ((NSView) -> Void)?
    var onHover: ((Bool) -> Void)?
    /// Nil when icons cannot be rearranged here.
    var onDrag: ((DragPhase) -> Void)?
    /// Selected with the keyboard, or its menu is up.
    var isLit = false { didSet { if isLit != oldValue { paint() } } }

    private var pressStart: NSPoint?
    private var dragging = false
    private var isPressed = false { didSet { if isPressed != oldValue { paint() } } }
    private var isInside = false { didSet { if isInside != oldValue { paint(); onHover?(isInside) } } }
    private var tracking: NSTrackingArea?

    static func fill(lit: Bool, inside: Bool, pressed: Bool) -> CGFloat {
        if pressed { return 0.28 }
        if lit { return 0.2 }
        return inside ? 0.14 : 0
    }

    private func paint() {
        let alpha = Self.fill(lit: isLit || dragging, inside: isInside, pressed: isPressed)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = alpha == 0 ? nil : NSColor.labelColor.withAlphaComponent(alpha).cgColor
        }
    }

    /// For VoiceOver and `performClick`.
    @objc func pressed() { onOpen?(self) }

    // The panel is usually not key, so the first click must count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onSecondary?(self)
            return
        }
        pressStart = event.locationInWindow
        dragging = false
        isPressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressStart else { return }
        let point = event.locationInWindow
        let offset = CGSize(width: point.x - pressStart.x, height: pressStart.y - point.y)
        if !dragging, onDrag != nil, hypot(offset.width, offset.height) > 4 {
            dragging = true
            isPressed = false
            onDrag?(.began)
            paint()
        }
        if dragging {
            onDrag?(.moved(offset))
        } else {
            isPressed = bounds.contains(convert(point, from: nil))
        }
    }

    override func mouseUp(with event: NSEvent) {
        let opens = isPressed && !dragging
        pressStart = nil
        isPressed = false
        if dragging {
            dragging = false
            onDrag?(.ended)
            checkHover()
            paint()
        } else if opens {
            onOpen?(self)
        }
    }

    override func rightMouseDown(with event: NSEvent) { onSecondary?(self) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isInside = true }
    override func mouseExited(with event: NSEvent) { isInside = false }

    /// After a menu or a drag, when enter and exit were not delivered.
    func checkHover() {
        guard let window else { return }
        isInside = bounds.contains(convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil))
    }
}

private struct MenuBarBarIcon: NSViewRepresentable {
    let entry: MenuBarOverflowPanel.Entry
    let iconSize: CGFloat
    let dimmed: Bool
    let lit: Bool
    let model: MenuBarOverflowPanel.Model
    let onOpen: (MenuBarOverflowPanel.Entry, NSView) -> Void
    let onSecondary: (MenuBarOverflowPanel.Entry, NSView) -> Void
    let onHover: (MenuBarOverflowPanel.Entry?, NSView) -> Void
    let onDrag: (MenuBarOverflowPanel.Entry, MenuBarBarIconView.DragPhase) -> Void

    /// The icon with a small lock, so a disabled one reads as disabled
    /// without being hard to recognize.
    private func image(size: CGFloat) -> NSImage? {
        guard let base = entry.icon ?? NSImage(systemSymbolName: "square.dashed", accessibilityDescription: nil) else { return nil }
        guard dimmed else {
            let plain = base.copy() as? NSImage
            plain?.size = NSSize(width: size, height: size)
            return plain
        }
        let lock = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.white]))
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            base.draw(in: rect)
            let badge = NSRect(x: rect.maxX - 11, y: rect.minY - 1, width: 12, height: 12)
            NSColor.black.withAlphaComponent(0.8).setFill()
            NSBezierPath(ovalIn: badge).fill()
            lock?.draw(in: badge.insetBy(dx: 2.5, dy: 2.5))
            return true
        }
    }

    final class Drawn { var key = "" }
    func makeCoordinator() -> Drawn { Drawn() }

    func makeNSView(context: Context) -> MenuBarBarIconView {
        let button = MenuBarBarIconView()
        button.title = ""
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.focusRingType = .none
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        button.layer?.cornerCurve = .continuous
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.target = button
        button.action = #selector(MenuBarBarIconView.pressed)
        return button
    }

    func updateNSView(_ button: MenuBarBarIconView, context: Context) {
        model.views[entry.id] = .init(button)
        // Runs for every hover, so the image is only redrawn when it changes.
        let key = "\(entry.id) \(entry.item.pid) \(iconSize) \(dimmed)"
        if context.coordinator.key != key {
            context.coordinator.key = key
            button.image = image(size: iconSize)
            button.alphaValue = dimmed ? 0.65 : 1
            button.setAccessibilityLabel(MenuBarBarCaption.text(for: entry, dimmed: dimmed))
        }
        button.isLit = lit
        button.onHover = { [entry, onHover, weak button] inside in if let button { onHover(inside ? entry : nil, button) } }
        button.onOpen = { [entry, onOpen] view in onOpen(entry, view) }
        button.onSecondary = { [entry, onSecondary] view in onSecondary(entry, view) }
        button.onDrag = model.canReorder ? { [entry, onDrag] phase in onDrag(entry, phase) } : nil
    }
}

private struct MenuBarOverflowContent: View {
    @ObservedObject var model: MenuBarOverflowPanel.Model
    let look: MenuBarOverflowPanel.Look
    let onOpen: (MenuBarOverflowPanel.Entry, NSView) -> Void
    let onSecondary: (MenuBarOverflowPanel.Entry, NSView) -> Void
    let onHover: (MenuBarOverflowPanel.Entry?, NSView) -> Void
    let onDrag: (MenuBarOverflowPanel.Entry, MenuBarBarIconView.DragPhase) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(model.rows) { row in
                VStack(alignment: .leading, spacing: 2) {
                    if let title = row.title { Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 4) }
                    icons(row)
                }
            }
        }
        .padding(6)
        .modifier(MenuBarBarBackground(look: look))
    }

    /// Placed by slot, so an icon slides when its slot changes and the dragged
    /// one can follow the pointer.
    private func icons(_ row: MenuBarOverflowPanel.Row) -> some View {
        let grid = model.grid(row, iconSize: look.iconSize)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(row.entries.enumerated()), id: \.element.id) { index, entry in
                let drag = model.drag.flatMap { $0.id == entry.id ? $0 : nil }
                let slot = grid.origin(index)
                MenuBarBarIcon(
                    entry: entry, iconSize: look.iconSize, dimmed: model.isDimmed(entry),
                    lit: model.selected == entry.id || model.opening == entry.id, model: model,
                    onOpen: onOpen, onSecondary: onSecondary, onHover: onHover, onDrag: onDrag
                )
                .frame(width: grid.tile, height: grid.tile)
                .offset(x: drag.map { $0.start.x + $0.offset.width } ?? slot.x, y: drag.map { $0.start.y + $0.offset.height } ?? slot.y)
                .zIndex(drag == nil ? 0 : 1)
                .animation(reduceMotion || drag != nil ? nil : .snappy(duration: 0.18), value: index)
            }
        }
        .frame(width: grid.size.width, height: grid.size.height, alignment: .topLeading)
    }
}

/// What an icon is called, and why it may be disabled. Pure.
enum MenuBarBarCaption {
    static func name(for entry: MenuBarOverflowPanel.Entry) -> String {
        if entry.item.isSystemHost { return entry.item.displayTitle }
        let owner = entry.item.ownerName
        let title = entry.item.title
        guard !title.isEmpty, title != owner, title.count <= 30, !title.contains(".") else { return owner }
        return "\(owner) (\(title))"
    }

    /// The name in medium weight, the reason after it in a quieter color.
    static func attributed(for entry: MenuBarOverflowPanel.Entry, dimmed: Bool) -> AttributedString {
        var result = AttributedString(name(for: entry))
        result.font = .system(size: 11, weight: .medium)
        guard dimmed else { return result }
        var reason = AttributedString(" opens only from the menu bar. Keep it in Visible to use it.")
        reason.foregroundColor = .secondary
        result.append(reason)
        return result
    }

    static func text(for entry: MenuBarOverflowPanel.Entry, dimmed: Bool) -> String {
        dimmed ? "\(name(for: entry)) opens only from the menu bar" : name(for: entry)
    }
}

private struct MenuBarBarBackground: ViewModifier {
    let look: MenuBarOverflowPanel.Look

    func body(content: Content) -> some View {
        if let dock = look.dock {
            content.dockBackground(dock, in: RoundedRectangle(cornerRadius: look.cornerRadius, style: .continuous))
        } else {
            content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: look.cornerRadius, style: .continuous))
        }
    }
}
