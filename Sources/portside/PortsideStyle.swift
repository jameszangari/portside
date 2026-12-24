import AppKit
import SwiftUI
import os.log

/// The one look every Portside surface is drawn with: the dock, its labels,
/// menus, groups and stacks, the menu bar shape, the Portside Bar, Command
/// Center and the App Switcher. Edited in Settings > Appearance > Portside
/// style, and stored as the dock's `background` and `cornerRadius`.
///
/// The Top Notch stays black to blend with the hardware notch, and widgets
/// keep their own card.
enum PortsideStyle {
    /// Close to the system menu's corner, so the row highlight still fits.
    static let menuCorner: CGFloat = 14
    static let commandCenterCorner: CGFloat = 28
    /// Small panels inside another surface.
    static let smallCorner: CGFloat = 12

    /// The saved look. Set by DockEngine, for windows that hold no DockModel.
    static var source: () -> DockLook = { DockLook(cornerRadius: DockModel.defaultCornerRadius) }

    /// The look for a surface that opens over other windows.
    static func current(largestCorner: CGFloat = .infinity) -> DockLook {
        source().overWindows(largestCorner: largestCorner)
    }
}

extension DockLook {
    /// This look for a surface that opens over other windows: corners no
    /// larger than `largestCorner`, and a see-through background gets at least
    /// the Dock's blur, or the text behind would show between the rows.
    func overWindows(largestCorner: CGFloat = .infinity) -> DockLook {
        var look = self
        look.cornerRadius = min(look.cornerRadius, largestCorner)
        if look.background.style == .solid, look.background.solid.opacity < 0.95 { look.background.solid.blur = true }
        look.background.glass.blurRadius = max(look.background.glass.blurRadius, GlassBackground().blurRadius)
        return look
    }
}

extension View {
    /// The shared background with the shade that keeps text readable on it.
    func portsideSurface(_ look: DockLook, shadow: Bool = false) -> some View {
        dockTextScrim(look).dockBackground(look, shadow: shadow)
    }

    /// The same in another shape (a label's bubble, the switcher's panel).
    func portsideSurface<S: InsettableShape>(_ look: DockLook, in shape: S, shadow: Bool = false) -> some View {
        background { shape.fill(look.textScrim) }.dockBackground(look, in: shape, shadow: shadow)
    }
}

/// A small name label drawn in the shared style.
struct PortsideLabelSurface: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content.portsideSurface(PortsideStyle.current(), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// MARK: - Menus

extension NSMenu {
    /// `popUp(positioning:at:in:)` with Portside's style.
    @discardableResult
    func popUpStyled(at point: NSPoint, in view: NSView?) -> Bool {
        let backdrop = PortsideMenuBackdrop()
        backdrop.start(self)
        defer { backdrop.stop() }
        return popUp(positioning: nil, at: point, in: view)
    }
}

/// Styles the Portside logo's menu, which SwiftUI opens by itself. The app's
/// main menu and Settings' own controls stay native.
final class PortsideStatusMenuStyler {
    private var backdrop: PortsideMenuBackdrop?
    private var tokens: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] note in
                guard let self, let menu = note.object as? NSMenu, menu !== NSApp.mainMenu else { return }
                self.backdrop?.stop()
                self.backdrop = PortsideMenuBackdrop()
                // SwiftUI fills its menus after this, so the logo's is
                // recognized when its window appears. AppKit reads the
                // appearance now, though: an empty menu gets it on trust, and
                // any other one still reads well and is put back below.
                if menu.items.isEmpty { self.backdrop?.setTextColors(menu) }
                self.backdrop?.start(menu, while: Self.isStatusMenu)
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] note in
                guard let self, let menu = note.object as? NSMenu, menu !== NSApp.mainMenu else { return }
                if !Self.isStatusMenu(menu), String(describing: type(of: menu)).contains("SwiftUI") { menu.appearance = nil }
                self.backdrop?.stop()
                self.backdrop = nil
            },
        ]
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

    /// Its first row is the plain title "Portside" (see `PortsideApp.body`).
    static func isStatusMenu(_ menu: NSMenu) -> Bool {
        guard menu !== NSApp.mainMenu, menu.supermenu == nil, let first = menu.items.first else { return false }
        return first.title == "Portside" && !first.hasSubmenu
    }
}

/// Draws the shared background behind an open NSMenu and its submenus. The
/// menu itself stays AppKit's: rows, highlight, keys, Option items, VoiceOver.
///
/// AppKit has no API for a menu's background. Its window holds one public
/// `NSGlassEffectView` whose content is the rows (macOS 26 and 27), so the
/// rows are moved out of the glass onto Portside's. If a macOS
/// update changes that layout, nothing is found and the menu keeps the system
/// look. Menu windows are made new each time, so there is nothing to undo.
final class PortsideMenuBackdrop {
    private static let logger = Logger(subsystem: "com.james.portside", category: "PortsideStyle")
    private static let windowClass = "NSPopupMenuWindow"

    private let look: DockLook
    private var observer: CFRunLoopObserver?
    /// Windows already handled, styled or not.
    private var seen: Set<ObjectIdentifier> = []

    init(look: DockLook = PortsideStyle.current(largestCorner: PortsideStyle.menuCorner)) { self.look = look }

    /// Styles menu windows as they appear until `stop`. Runs when the run loop
    /// is about to sleep, ahead of Core Animation's commit (order 2000000), so
    /// a menu's first frame already has the background. No timer. `applies`
    /// is asked each time, for a menu that is still being filled.
    func start(_ menu: NSMenu, while applies: @escaping (NSMenu) -> Bool = { _ in true }) {
        if applies(menu) { setTextColors(menu) }
        let created = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self, weak menu] _, _ in
            guard let self, let menu, applies(menu) else { return }
            self.setTextColors(menu)
            self.styleNewWindows()
        }
        observer = created
        CFRunLoopAddObserver(CFRunLoopGetMain(), created, .commonModes)
    }

    func stop() {
        if let observer { CFRunLoopObserverInvalidate(observer) }
        observer = nil
    }

    /// Text that reads on this background. A menu draws its rows in its own
    /// appearance and ignores its window's, so it is set before rows are drawn,
    /// submenus included.
    func setTextColors(_ menu: NSMenu) {
        let name: NSAppearance.Name = look.contentScheme == .dark ? .darkAqua : .aqua
        if menu.appearance?.name != name { menu.appearance = NSAppearance(named: name) }
        for item in menu.items { item.submenu.map(setTextColors) }
    }

    private func styleNewWindows() {
        for window in NSApp.windows where window.isVisible && window.className == Self.windowClass {
            guard seen.insert(ObjectIdentifier(window)).inserted else { continue }
            if !Self.apply(look, to: window) {
                Self.logger.error("menu window has no glass view to replace, keeping the system look")
            }
        }
    }

    /// False, with the window untouched, if it is not laid out as expected.
    @discardableResult
    static func apply(_ look: DockLook, to window: NSWindow) -> Bool {
        guard let root = window.contentView, let glass = glassView(in: root),
              let rows = glass.contentView, let host = glass.superview else { return false }
        let background = NSHostingView(rootView: PortsideMenuBackground(look: look))
        background.sizingOptions = []
        background.frame = glass.frame
        background.autoresizingMask = [.width, .height]

        glass.contentView = nil
        glass.isHidden = true
        rows.removeFromSuperview()
        rows.translatesAutoresizingMaskIntoConstraints = true
        rows.frame = glass.frame
        rows.autoresizingMask = [.width, .height]
        // The menu's own appearance suits its text (see `setTextColors`); the
        // background keeps the system's, as the dock's does.
        background.appearance = NSApp.effectiveAppearance
        host.addSubview(background)
        host.addSubview(rows)
        window.invalidateShadow()
        return true
    }

    private static func glassView(in view: NSView) -> NSGlassEffectView? {
        if let glass = view as? NSGlassEffectView { return glass }
        for child in view.subviews {
            if let glass = glassView(in: child) { return glass }
        }
        return nil
    }
}

private struct PortsideMenuBackground: View {
    let look: DockLook

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .portsideSurface(look)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}
