import AppKit
import SwiftUI
import os.log

/// What the dock's right-click menus are drawn on.
enum DockMenuStyle: String, Codable, CaseIterable, Sendable {
    case system, dock

    var title: String {
        switch self {
        case .system: "macOS"
        case .dock: "Match Dock"
        }
    }

    /// Close to the system menu's corner, so the row highlight still fits.
    static let largestCorner: CGFloat = 14

    /// Nil leaves the menu as macOS draws it.
    func look(dock: DockLook) -> DockLook? {
        self == .dock ? dock.overWindows(largestCorner: Self.largestCorner) : nil
    }
}

extension DockLook {
    /// This look for a panel that opens over other windows: corners no larger
    /// than `largestCorner`, and a see-through color gets a blur, or the text
    /// behind would show between the rows.
    func overWindows(largestCorner: CGFloat) -> DockLook {
        var look = self
        look.cornerRadius = min(look.cornerRadius, largestCorner)
        if look.background.style == .solid, look.background.solid.opacity < 0.95 { look.background.solid.blur = true }
        return look
    }
}

/// Draws the Dock's background behind an open NSMenu and its submenus. The
/// menu itself stays AppKit's: rows, highlight, keys, Option items, VoiceOver.
///
/// AppKit has no API for a menu's background. Its window holds one public
/// `NSGlassEffectView` whose content is the rows (macOS 26 and 27), so the
/// rows are moved out of the glass onto the Dock's background. If a macOS
/// update changes that layout, nothing is found and the menu keeps the system
/// look. Menu windows are made new each time, so there is nothing to undo.
final class DockMenuBackdrop {
    private static let logger = Logger(subsystem: "com.james.portside", category: "DockMenuStyle")
    private static let windowClass = "NSPopupMenuWindow"

    private let look: DockLook
    private var observer: CFRunLoopObserver?
    /// Windows already handled, styled or not.
    private var seen: Set<ObjectIdentifier> = []

    init(look: DockLook) { self.look = look }

    /// Styles menu windows as they appear until `stop`. Runs when the run loop
    /// is about to sleep, ahead of Core Animation's commit (order 2000000), so
    /// a menu's first frame already has the background. No timer.
    func start() {
        let created = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
            self?.styleNewWindows()
        }
        observer = created
        CFRunLoopAddObserver(CFRunLoopGetMain(), created, .commonModes)
    }

    func stop() {
        if let observer { CFRunLoopObserverInvalidate(observer) }
        observer = nil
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
        let background = NSHostingView(rootView: DockMenuBackground(look: look))
        background.sizingOptions = []
        background.frame = glass.frame
        background.autoresizingMask = [.width, .height]

        glass.contentView = nil
        glass.isHidden = true
        rows.removeFromSuperview()
        rows.translatesAutoresizingMaskIntoConstraints = true
        rows.frame = glass.frame
        rows.autoresizingMask = [.width, .height]
        // Text that reads on this background. Only the rows: the background
        // follows the system appearance, as the dock's does.
        rows.appearance = NSAppearance(named: look.contentScheme == .dark ? .darkAqua : .aqua)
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

private struct DockMenuBackground: View {
    let look: DockLook

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .dockTextScrim(look)
            .dockBackground(look)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}
