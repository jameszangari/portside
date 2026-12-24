import AppKit
import Combine
import SwiftUI

/// What Portside's own menu bar control looks like. `off` removes it; the
/// shelf then opens from an empty-bar click or a shortcut.
enum MenuBarControlIcon: String, Codable, CaseIterable, Identifiable {
    case eye, chevron, dots, grid, off, symbol, image
    var id: String { rawValue }
    var title: String {
        switch self {
        case .eye: "Eye"
        case .chevron: "Chevron"
        case .dots: "Dots"
        case .grid: "Grid"
        case .off: "No icon"
        case .symbol: "Symbol"
        case .image: "Your image"
        }
    }

    /// The state, not the action: closed while the items are hidden.
    func symbol(hidden: Bool) -> String? {
        switch self {
        case .eye: hidden ? "eye.slash" : "eye"
        case .chevron: hidden ? "chevron.left.2" : "chevron.right.2"
        case .dots: hidden ? "ellipsis.circle" : "ellipsis.circle.fill"
        case .grid: hidden ? "square.grid.2x2" : "square.grid.2x2.fill"
        case .off, .symbol, .image: nil
        }
    }
}

/// The outline drawn behind the real menu bar.
enum MenuBarShape: String, Codable, CaseIterable, Identifiable {
    case none, full, notch, pills
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "None"
        case .full: "Full bar"
        case .notch: "Split at the notch"
        case .pills: "Pills around items"
        }
    }
}

/// Saved in dock.json under `menuBarTriggers.look`. Every key is optional.
/// Backgrounds and corners are not here: they come from `PortsideStyle`.
struct MenuBarLook: Codable, Equatable {
    static let cornerRange: ClosedRange<Double> = 0...28
    static let iconSizeRange: ClosedRange<Double> = 16...32

    var controlIcon = MenuBarControlIcon.eye
    /// With `symbol`: the SF Symbol picked in Settings.
    var customSymbol: String?
    /// With `image`: a file in Portside's support folder, see `MenuBarControlImage`.
    var customImage: String?
    /// Drawn in the menu bar's own color, like a system icon.
    var customImageIsTemplate = true
    var barIconSize = 22.0
    var shape = MenuBarShape.none
    var shadow = false
    /// Animates the menu bar's background while music plays.
    var visualizer = MenuBarVisualizerSettings()

    init() {}

    private enum CodingKeys: String, CodingKey {
        case controlIcon, customSymbol, customImage, customImageIsTemplate, barIconSize, shape, shadow, visualizer
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        controlIcon = c.value(.controlIcon, or: MenuBarControlIcon.eye)
        customSymbol = try? c.decodeIfPresent(String.self, forKey: .customSymbol)
        customImage = try? c.decodeIfPresent(String.self, forKey: .customImage)
        customImageIsTemplate = c.value(.customImageIsTemplate, or: true)
        barIconSize = c.value(.barIconSize, or: 22.0)
        shape = c.value(.shape, or: MenuBarShape.none)
        shadow = c.value(.shadow, or: false)
        visualizer = c.value(.visualizer, or: MenuBarVisualizerSettings())
        self = sanitized
    }

    var sanitized: MenuBarLook {
        var copy = self
        copy.barIconSize = min(max(barIconSize, Self.iconSizeRange.lowerBound), Self.iconSizeRange.upperBound)
        copy.visualizer = visualizer.sanitized
        return copy
    }

    /// The SF Symbol to draw. While the items show, a suggested symbol swaps
    /// for its open form and any other fills in, when it has a filled form. Nil means no symbol: an image, or no icon.
    func controlSymbol(hidden: Bool, exists: (String) -> Bool = { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }) -> String? {
        guard controlIcon == .symbol else { return controlIcon.symbol(hidden: hidden) }
        guard let customSymbol, exists(customSymbol) else { return MenuBarControlIcon.eye.symbol(hidden: hidden) }
        if let choice = MenuBarIconChoice.choice(for: customSymbol) {
            return !hidden && exists(choice.shown) ? choice.shown : customSymbol
        }
        let filled = customSymbol + ".fill"
        return !hidden && !customSymbol.hasSuffix(".fill") && exists(filled) ? filled : customSymbol
    }

    /// The artwork for the control, sized for the menu bar.
    func controlArtwork(hidden: Bool, description: String) -> NSImage? {
        if controlIcon == .image, let customImage, let image = MenuBarControlImage.load(customImage, isTemplate: customImageIsTemplate) {
            image.accessibilityDescription = description
            return image
        }
        guard let name = controlSymbol(hidden: hidden) ?? (controlIcon == .image ? MenuBarControlIcon.eye.symbol(hidden: hidden) : nil) else { return nil }
        return NSImage(systemSymbolName: name, accessibilityDescription: description)
    }

    /// How the Portside Bar draws, given Portside's current look.
    func panelLook(dock: DockLook) -> MenuBarOverflowPanel.Look {
        .init(dock: dock.overWindows(), cornerRadius: dock.cornerRadius, iconSize: barIconSize)
    }
}

/// The user's own menu bar icon: copied into Portside's support folder as a
/// small PNG, so the original can move or go away.
enum MenuBarControlImage {
    private static let largestFile = 10 * 1024 * 1024
    private static let largestSide: CGFloat = 64
    private static let menuBarHeight: CGFloat = 18
    private static let menuBarWidest: CGFloat = 26

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("com.james.portside", isDirectory: true)
    }

    /// Returns the new file's name and whether it suits being drawn in the
    /// menu bar's color (a shape on transparency does, a full picture doesn't).
    static func store(from source: URL, replacing previous: String?, in folder: URL = MenuBarControlImage.folder) -> (name: String, isTemplate: Bool)? {
        guard let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= largestFile,
              let image = NSImage(contentsOf: source), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(largestSide / max(image.size.width, image.size.height), 1)
        let width = max(Int((image.size.width * scale).rounded()), 1)
        let height = max(Int((image.size.height * scale).rounded()), 1)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return nil }
        // Scaling softens the edge of even a solid picture, so a few see-through
        // pixels do not make it a shape.
        var clear = 0
        for x in 0..<width {
            for y in 0..<height where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 1) < 0.5 { clear += 1 }
        }
        let transparent = clear * 100 > width * height
        let name = "menu-bar-icon-\(UUID().uuidString).png"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch {
            return nil
        }
        if let previous { try? FileManager.default.removeItem(at: folder.appendingPathComponent(previous)) }
        return (name, transparent)
    }

    /// `name` comes from dock.json, so it may only name a file in the folder.
    static func load(_ name: String, isTemplate: Bool, in folder: URL = MenuBarControlImage.folder) -> NSImage? {
        guard name == (name as NSString).lastPathComponent, let image = NSImage(contentsOf: folder.appendingPathComponent(name)), image.size.height > 0 else { return nil }
        let ratio = image.size.width / image.size.height
        let width = min(menuBarHeight * ratio, menuBarWidest)
        image.size = NSSize(width: width, height: width / ratio)
        image.isTemplate = isTemplate
        return image
    }
}

/// Parts of the menu bar Portside itself occupies (the attached Top Notch),
/// so a shape can stop at their edges. Main thread only.
enum MenuBarReservedSpans {
    struct Span: Equatable {
        /// The display it is on.
        var screen: CGRect
        /// From the display's left edge.
        var range: ClosedRange<CGFloat>
    }

    static let didChange = Notification.Name("com.james.portside.menuBarReservedSpansChanged")
    private(set) static var current: [Span] = []

    static func update(_ spans: [Span]) {
        guard spans != current else { return }
        current = spans
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// Where the outlines go, in a display's bar with its origin top-left. Pure.
enum MenuBarStylePlan {
    /// Status-item thickness can be shorter than the display's menu bar.
    /// Measure the reserved top strip, retaining a fallback for auto-hide.
    static func barFrame(screen: CGRect, visible: CGRect, statusThickness: CGFloat, safeTop: CGFloat) -> CGRect {
        let height = min(screen.height, max(statusThickness, safeTop, screen.maxY - visible.maxY))
        return CGRect(x: screen.minX, y: screen.maxY - height, width: screen.width, height: height)
    }

    /// The hardware notch widened to cover whatever sits around it.
    static func blocked(notch: ClosedRange<CGFloat>?, reserved: ClosedRange<CGFloat>?) -> ClosedRange<CGFloat>? {
        guard let notch, let reserved else { return notch ?? reserved }
        return min(notch.lowerBound, reserved.lowerBound)...max(notch.upperBound, reserved.upperBound)
    }

    private static let pillInset: CGFloat = 2
    private static let pillPadding: CGFloat = 8
    private static let edge: CGFloat = 4

    static func rects(shape: MenuBarShape, size: CGSize, notch: ClosedRange<CGFloat>?, menusEnd: CGFloat?, itemsStart: CGFloat?) -> [CGRect] {
        let bar = CGRect(origin: .zero, size: size)
        switch shape {
        case .none:
            return []
        case .full:
            return [bar]
        case .notch:
            // Built like pills, so the two read as the same style.
            let height = size.height - pillInset * 2
            guard let notch else { return [CGRect(x: edge, y: pillInset, width: size.width - edge * 2, height: height)] }
            return [
                CGRect(x: edge, y: pillInset, width: notch.lowerBound - edge * 2, height: height),
                CGRect(x: notch.upperBound + edge, y: pillInset, width: size.width - notch.upperBound - edge * 2, height: height),
            ]
        case .pills:
            let height = size.height - pillInset * 2
            var result: [CGRect] = []
            if let menusEnd, menusEnd > edge {
                let right = min(menusEnd + pillPadding, notch.map { $0.lowerBound - edge } ?? size.width)
                result.append(CGRect(x: edge, y: pillInset, width: right - edge, height: height))
            }
            if let itemsStart, itemsStart < size.width {
                let left = max(itemsStart - pillPadding, notch.map { $0.upperBound + edge } ?? 0)
                result.append(CGRect(x: left, y: pillInset, width: size.width - edge - left, height: height))
            }
            return result.filter { $0.width > 0 }
        }
    }
}

/// Which displays show a full-screen app with the menu bar gone, where the
/// bar's styling would frame nothing.
enum MenuBarCoverage {
    struct Window {
        let pid: pid_t
        let owner: String
        let layer: Int
        /// Origin top left of the primary display.
        let frame: CGRect
    }

    /// The displays, given in the windows' coordinates, that are covered. Pure.
    ///
    /// A full-screen Space has macOS's own backdrop, just over the wallpaper.
    /// The bar's window stays listed there, so it says nothing; the bar shows
    /// only when macOS is set to keep it (`barInFullScreen`).
    ///
    /// An app can also fill a normal Space (many games). Both signs are needed
    /// then: an auto-hidden bar is gone too with nothing covering the display,
    /// and a window can fill a display whose bar is still there.
    static func covered(displays: [CGRect], windows: [Window], barInFullScreen: Bool, isApp: (pid_t) -> Bool) -> Set<Int> {
        let barLayer = Int(CGWindowLevelForKey(.mainMenuWindow))
        let backdropLayer = Int(CGWindowLevelForKey(.desktopWindow)) + 1
        return Set(displays.indices.filter { index in
            let display = displays[index]
            if windows.contains(where: { $0.owner == "WindowManager" && $0.layer == backdropLayer && $0.frame.contains(display) }) {
                return !barInFullScreen
            }
            let bar = windows.contains {
                $0.owner == "Window Server" && $0.layer == barLayer && $0.frame.minY == display.minY
                    && $0.frame.minX < display.maxX && $0.frame.maxX > display.minX
            }
            return !bar && windows.contains { $0.layer >= 0 && $0.frame.contains(display) && isApp($0.pid) }
        })
    }

    /// Nil when the window list cannot be read.
    nonisolated static func read(displays: [CGRect], barInFullScreen: Bool) -> Set<Int>? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]], !list.isEmpty else { return nil }
        let windows = list.compactMap { window -> Window? in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Window(pid: pid, owner: window[kCGWindowOwnerName as String] as? String ?? "", layer: layer, frame: frame)
        }
        let own = getpid()
        // Regular apps only: the Dock and capture tools cover displays too.
        return covered(displays: displays, windows: windows, barInFullScreen: barInFullScreen) {
            $0 != own && NSRunningApplication(processIdentifier: $0)?.activationPolicy == .regular
        }
    }
}

/// Says when a full-screen app takes or leaves a display, for the Top Notch.
/// Reads on app and Space changes, and on a slow timer for a game that fills
/// its display later, which nothing announces. Main queue only.
final class MenuBarCoverageWatcher {
    var onChange: (() -> Void)?
    /// The covered displays, by `NSScreen.frame`.
    private(set) var covered: Set<CGRect> = []
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var isReading = false

    func start() {
        guard timer == nil else { return }
        observers = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification].map { name in
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.read() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.read() }
        timer?.tolerance = 0.3
        read()
    }

    func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        timer?.invalidate()
        timer = nil
        covered = []
    }

    private func read() {
        guard !isReading else { return }
        isReading = true
        let frames = NSScreen.screens.map(\.frame)
        let top = frames.first?.maxY ?? 0
        let displays = frames.map { CGRect(x: $0.minX, y: top - $0.maxY, width: $0.width, height: $0.height) }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // A menu bar kept in full screen changes nothing for the notch.
            let found = MenuBarCoverage.read(displays: displays, barInFullScreen: false)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isReading = false
                // A failed read keeps the last answer.
                guard self.timer != nil, let found else { return }
                let next = Set(found.map { frames[$0] })
                guard next != self.covered else { return }
                self.covered = next
                self.onChange?()
            }
        }
    }
}

/// The outlines the menu bar shape draws on each display, for the music
/// visualizer to match. Empty while no shape is drawn.
@MainActor
final class MenuBarShapeOutlines: ObservableObject {
    struct Outline: Equatable {
        /// The bar's frame on screen; `rects` are inside it, top left origin.
        let frame: CGRect
        let rects: [CGRect]
        let cornerRadius: CGFloat
        /// A full-screen app hides this bar: draw nothing on it.
        var covered = false
    }

    static let shared = MenuBarShapeOutlines()
    /// Windows that must stay above the shape (the music visualizer's), at
    /// the same level. Raised each time the shape orders its own windows.
    var above: () -> [NSWindow] = { [] }
    @Published private(set) var outlines: [Outline] = []

    func set(_ next: [Outline]) {
        if next != outlines { outlines = next }
    }

    /// The outline on the bar at `frame`, nil when that bar has no shape.
    func outline(for frame: CGRect) -> Outline? {
        outlines.first { $0.frame == frame && !$0.rects.isEmpty }
    }

    /// By the bar's top left corner: its height can change by a point when the
    /// real bar goes away.
    func isCovered(_ frame: CGRect) -> Bool {
        outlines.contains { $0.covered && $0.frame.minX == frame.minX && $0.frame.maxY == frame.maxY }
    }
}

/// Draws the chosen outline just under the real menu bar's items. A plain
/// window below their level, so it needs no permission and takes no clicks.
/// Geometry is read only for pills, and only while they are chosen.
@MainActor
final class MenuBarStyleOverlay {
    private struct Layout: Equatable {
        var rects: [CGRect]
        var look: DockLook
        var shadow: Bool
        var covered: Bool
    }

    private var look = MenuBarLook()
    private var dock = PortsideStyle.source()
    /// Music plays: the shape-while-playing override applies.
    private var musicPlaying = false
    private var playback: AnyCancellable?
    /// The shape drawn now: the override while music plays, else the usual one.
    private var shape: MenuBarShape {
        musicPlaying ? look.visualizer.playingShape ?? look.shape : look.shape
    }
    /// The fill, corners and shadow drawn now: the music look while music
    /// plays, when one is set.
    private var style: (fill: DockLook, shadow: Bool) {
        if musicPlaying, let playing = look.visualizer.playingLook {
            return (DockLook(background: playing.background, cornerRadius: playing.cornerRadius), playing.shadow)
        }
        return (dock, look.shadow)
    }
    private var panels: [NSPanel] = []
    private var models: [MenuBarStyleModel] = []
    private var fadeWork: DispatchWorkItem?
    private var layouts: [Layout] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var timer: Timer?
    private var task: Task<Void, Never>?
    /// Where the front app's menus last ended, for a read that fails.
    private var lastMenus: (pid: pid_t, end: CGFloat)?
    /// Displays whose bar a full-screen app hides, by index.
    private var covered: Set<Int> = []
    /// Pills follow the icons, and a game can take the whole display well
    /// after it came to the front, which nothing announces.
    private static let refreshInterval: TimeInterval = 1.5

    func apply(_ next: MenuBarLook, dock: DockLook) {
        if playback == nil {
            playback = MenuBarMusicPlayback.shared.$isPlaying.removeDuplicates().dropFirst().sink { [weak self] playing in
                MainActor.assumeIsolated { self?.setMusicPlaying(playing) }
            }
            musicPlaying = MenuBarMusicPlayback.shared.isPlaying
        }
        let before = shape
        look = next
        self.dock = dock
        let changedShape = shape != before
        if changedShape || observers.isEmpty { rewatch() }
        refresh()
    }

    private func setMusicPlaying(_ playing: Bool) {
        let before = shape
        let styleBefore = style
        musicPlaying = playing
        if shape != before {
            rewatch()
            refresh()
        } else if style.fill != styleBefore.fill || style.shadow != styleBefore.shadow {
            refresh()
        }
    }

    func stop() {
        look = MenuBarLook()
        rewatch()
        refresh()
    }

    private func rewatch() {
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        timer?.invalidate()
        timer = nil
        guard shape != .none else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let watched: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.didActivateApplicationNotification),
            (workspace, NSWorkspace.activeSpaceDidChangeNotification),
            (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification),
            (NotificationCenter.default, MenuBarReservedSpans.didChange),
        ]
        for (center, name) in watched {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            observers.append((center, token))
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func refresh() {
        task?.cancel()
        guard shape != .none else {
            task = nil
            layout([])
            return
        }
        let needsItems = shape == .pills
        // Read here: the frontmost app is only current on the main thread.
        let front = NSWorkspace.shared.frontmostApplication?.livePID
        // Portside's own menus only answer Accessibility on its main thread.
        let frontIsSelf = front == ProcessInfo.processInfo.processIdentifier
        let ownMenus = needsItems && frontIsSelf ? MenuBarFrontMenus.end(pid: front) : nil
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let displays = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: primaryMaxY - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
        let barInFullScreen = Self.showsBarInFullScreen
        task = Task { [weak self] in
            let covered = await Task.detached(priority: .utility) { MenuBarCoverage.read(displays: displays, barInFullScreen: barInFullScreen) }.value
            let reading = needsItems ? await Task.detached(priority: .utility) { (frontIsSelf ? ownMenus : MenuBarFrontMenus.end(pid: front), MenuBarDrawnOwners.items()) }.value : (nil, nil)
            guard !Task.isCancelled else { return }
            guard let self else { return }
            // A failed read keeps the last answer.
            if let covered { self.covered = covered }
            if let front, let end = reading.0 { self.lastMenus = (front, end) }
            // A busy app can miss one read: keep its pill instead of blinking it off.
            let kept = self.lastMenus.flatMap { $0.pid == front ? $0.end : nil }
            self.layout(reading.0 ?? kept, reading.1)
        }
    }

    private func layout(_ menusEnd: CGFloat?, _ items: [MenuBarDrawnOwners.Item]?) {
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let (fill, shadow) = style
        layout(NSScreen.screens.enumerated().map { index, screen in
            let frame = Self.barFrame(on: screen)
            var notch: ClosedRange<CGFloat>?
            if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea, left.maxX < right.minX {
                notch = (left.maxX - frame.minX)...(right.minX - frame.minX)
            }
            notch = MenuBarStylePlan.blocked(notch: notch, reserved: MenuBarReservedSpans.current.first { $0.screen == screen.frame }?.range)
            let top = primaryMaxY - screen.frame.maxY
            let starts = (items ?? []).filter {
                $0.frame.width > 0 && $0.frame.midX >= frame.minX && $0.frame.midX <= frame.maxX && $0.frame.midY >= top && $0.frame.midY <= top + frame.height + 8
            }.map(\.frame.minX)
            let end = menusEnd.flatMap { $0 > frame.minX && $0 <= frame.maxX ? $0 - frame.minX : nil }
            let isCovered = covered.contains(index)
            let rects = isCovered ? [] : MenuBarStylePlan.rects(shape: shape, size: frame.size, notch: notch, menusEnd: end, itemsStart: starts.min().map { $0 - frame.minX })
            return (frame, Layout(rects: rects, look: fill, shadow: shadow, covered: isCovered))
        })
    }

    /// A change of shape (by hand, or the shape while music plays) morphs
    /// the outlines over this long; the shape coming or going fades.
    private static var morph: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration: 0.35)
    }

    private func layout(_ wanted: [(CGRect, Layout)]) {
        layouts = wanted.map(\.1)
        MenuBarShapeOutlines.shared.set(wanted.map { .init(frame: $0.0, rects: $0.1.rects, cornerRadius: $0.1.look.cornerRadius, covered: $0.1.covered) })
        guard !wanted.isEmpty else {
            fadeOut()
            return
        }
        fadeWork?.cancel()
        fadeWork = nil
        while panels.count > wanted.count {
            panels.removeLast().orderOut(nil)
            models.removeLast()
        }
        while panels.count < wanted.count {
            let model = MenuBarStyleModel()
            panels.append(Self.makePanel(model))
            models.append(model)
        }
        let barInFullScreen = Self.showsBarInFullScreen
        for (index, (frame, layout)) in wanted.enumerated() {
            let panel = panels[index]
            let model = models[index]
            let behavior = Self.behavior(barInFullScreen: barInFullScreen)
            if panel.collectionBehavior != behavior { panel.collectionBehavior = behavior }
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if !model.visible {
                // Coming back: start from the new outline and fade in.
                model.rects = layout.rects
                model.look = layout.look
                model.shadow = layout.shadow
            }
            if model.rects != layout.rects || model.look != layout.look || model.shadow != layout.shadow || !model.visible {
                withAnimation(Self.morph) {
                    model.rects = layout.rects
                    model.look = layout.look
                    model.shadow = layout.shadow
                    model.visible = true
                }
            }
            panel.orderFrontRegardless()
        }
        // The visualizer draws over the shape: an opaque fill must not hide it.
        for window in MenuBarShapeOutlines.shared.above() { window.orderFrontRegardless() }
    }

    /// No shape: fade the outlines out, then take the panels down.
    private func fadeOut() {
        guard !panels.isEmpty, fadeWork == nil else { return }
        withAnimation(Self.morph) { models.forEach { $0.visible = false } }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fadeWork = nil
                self.panels.forEach { $0.orderOut(nil) }
                self.panels = []
                self.models = []
            }
        }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (Self.morph == nil ? 0 : 0.4), execute: work)
    }

    private static func barFrame(on screen: NSScreen) -> CGRect {
        MenuBarStylePlan.barFrame(
            screen: screen.frame, visible: screen.visibleFrame,
            statusThickness: NSStatusBar.system.thickness, safeTop: screen.safeAreaInsets.top
        )
    }

    /// System Settings > Menu Bar keeps the bar on screen in full screen.
    /// Read only; off unless chosen.
    static var showsBarInFullScreen: Bool {
        CFPreferencesCopyAppValue("AppleMenuBarVisibleInFullscreen" as CFString, kCFPreferencesAnyApplication) as? Bool ?? false
    }

    /// Full-screen Spaces hide the bar, so the styling stays out of them
    /// unless the bar is kept there. `.fullScreenNone` has to say so: for an
    /// app without a Dock icon, leaving out `.fullScreenAuxiliary` alone still
    /// puts a window that joins all Spaces over full-screen apps. macOS
    /// ignores it while Portside has a Dock icon (Settings open), so
    /// `MenuBarCoverage` empties the panel too.
    static func behavior(barInFullScreen: Bool) -> NSWindow.CollectionBehavior {
        let base: NSWindow.CollectionBehavior = [.ignoresCycle, .stationary, .canJoinAllSpaces]
        return base.union(barInFullScreen ? .fullScreenAuxiliary : .fullScreenNone)
    }

    /// Internal for tests.
    static func makePanel(_ model: MenuBarStyleModel) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) - 1)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = behavior(barInFullScreen: showsBarInFullScreen)
        let content = NSHostingView(rootView: MenuBarStyleContent(model: model))
        // The panel is the menu bar itself, including the top safe area.
        content.safeAreaRegions = []
        // The panel's size comes from its display alone. By default the
        // outlines would set the window's minimum size and fight a display
        // change, which AppKit ends with an exception.
        content.sizingOptions = []
        panel.contentView = content
        return panel
    }
}

/// One panel's outlines. Kept for the panel's life, so a new shape morphs
/// from the old one instead of replacing the view.
@MainActor
final class MenuBarStyleModel: ObservableObject {
    @Published var rects: [CGRect] = []
    @Published var look = DockLook(background: DockBackground(), cornerRadius: 0)
    @Published var shadow = false
    @Published var visible = false
}

/// Outlines by position: the first of the old shape becomes the first of
/// the new one (a full bar narrows into the first pill), extra ones fade.
private struct MenuBarStyleContent: View {
    @ObservedObject var model: MenuBarStyleModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(model.rects.indices, id: \.self) { index in
                let rect = model.rects[index]
                Color.clear
                    .frame(width: rect.width, height: rect.height)
                    .dockBackground(model.look, in: RoundedRectangle(cornerRadius: min(model.look.cornerRadius, rect.height / 2), style: .continuous), shadow: model.shadow)
                    .offset(x: rect.minX, y: rect.minY)
                    .transition(.opacity)
            }
        }
        .opacity(model.visible ? 1 : 0)
    }
}
