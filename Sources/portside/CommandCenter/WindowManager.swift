import AppKit
import ApplicationServices

/// Where a window can go. Raw values are command names, so they are stable.
enum WindowPlacement: String, CaseIterable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case firstThird, centerThird, lastThird, firstTwoThirds, lastTwoThirds
    case maximize, almostMaximize, maximizeHeight, center, larger, smaller
    case nextDisplay, previousDisplay, fullScreen, restore

    var title: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .topLeft: return "Top Left Quarter"
        case .topRight: return "Top Right Quarter"
        case .bottomLeft: return "Bottom Left Quarter"
        case .bottomRight: return "Bottom Right Quarter"
        case .firstThird: return "First Third"
        case .centerThird: return "Center Third"
        case .lastThird: return "Last Third"
        case .firstTwoThirds: return "First Two Thirds"
        case .lastTwoThirds: return "Last Two Thirds"
        case .maximize: return "Maximize Window"
        case .almostMaximize: return "Almost Maximize Window"
        case .maximizeHeight: return "Maximize Height"
        case .center: return "Center Window"
        case .larger: return "Make Window Larger"
        case .smaller: return "Make Window Smaller"
        case .nextDisplay: return "Move to Next Display"
        case .previousDisplay: return "Move to Previous Display"
        case .fullScreen: return "Toggle Full Screen"
        case .restore: return "Restore Window"
        }
    }

    var symbol: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .topLeft: return "rectangle.inset.topleft.filled"
        case .topRight: return "rectangle.inset.topright.filled"
        case .bottomLeft: return "rectangle.inset.bottomleft.filled"
        case .bottomRight: return "rectangle.inset.bottomright.filled"
        case .firstThird, .firstTwoThirds: return "rectangle.leadingthird.inset.filled"
        case .centerThird: return "rectangle.center.inset.filled"
        case .lastThird, .lastTwoThirds: return "rectangle.trailingthird.inset.filled"
        case .maximize: return "rectangle.inset.filled"
        case .almostMaximize: return "rectangle.inset.filled"
        case .maximizeHeight: return "arrow.up.and.down"
        case .center: return "rectangle.center.inset.filled"
        case .larger: return "plus.rectangle"
        case .smaller: return "minus.rectangle"
        case .nextDisplay: return "rectangle.on.rectangle"
        case .previousDisplay: return "rectangle.on.rectangle"
        case .fullScreen: return "arrow.up.left.and.arrow.down.right"
        case .restore: return "arrow.uturn.backward"
        }
    }

    /// The frame inside `area` (top-left origin, y down), nil for the ones
    /// that are not a place on this display.
    func frame(for window: CGRect, in area: CGRect) -> CGRect? {
        func part(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            // Edges are rounded, not sizes, so neighbors meet without a gap.
            let left = (area.minX + area.width * x).rounded(), right = (area.minX + area.width * (x + width)).rounded()
            let top = (area.minY + area.height * y).rounded(), bottom = (area.minY + area.height * (y + height)).rounded()
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
        func resized(by change: CGFloat) -> CGRect {
            let width = min(max(window.width + change, 320), area.width), height = min(max(window.height + change * window.height / max(window.width, 1), 200), area.height)
            let frame = CGRect(x: window.midX - width / 2, y: window.midY - height / 2, width: width, height: height)
            return Self.contained(frame, in: area).integral
        }
        switch self {
        case .leftHalf: return part(0, 0, 0.5, 1)
        case .rightHalf: return part(0.5, 0, 0.5, 1)
        case .topHalf: return part(0, 0, 1, 0.5)
        case .bottomHalf: return part(0, 0.5, 1, 0.5)
        case .topLeft: return part(0, 0, 0.5, 0.5)
        case .topRight: return part(0.5, 0, 0.5, 0.5)
        case .bottomLeft: return part(0, 0.5, 0.5, 0.5)
        case .bottomRight: return part(0.5, 0.5, 0.5, 0.5)
        case .firstThird: return part(0, 0, 1 / 3, 1)
        case .centerThird: return part(1 / 3, 0, 1 / 3, 1)
        case .lastThird: return part(2 / 3, 0, 1 / 3, 1)
        case .firstTwoThirds: return part(0, 0, 2 / 3, 1)
        case .lastTwoThirds: return part(1 / 3, 0, 2 / 3, 1)
        case .maximize: return part(0, 0, 1, 1)
        case .almostMaximize: return part(0.05, 0.05, 0.9, 0.9)
        case .maximizeHeight: return CGRect(x: window.minX, y: area.minY, width: window.width, height: area.height)
        case .center:
            let width = min(window.width, area.width), height = min(window.height, area.height)
            return CGRect(x: (area.midX - width / 2).rounded(), y: (area.midY - height / 2).rounded(), width: width, height: height)
        case .larger: return resized(by: 80)
        case .smaller: return resized(by: -80)
        case .nextDisplay, .previousDisplay, .fullScreen, .restore: return nil
        }
    }

    /// Slides `frame` inside `area`; one that is too big starts at its corner.
    static func contained(_ frame: CGRect, in area: CGRect) -> CGRect {
        var frame = frame
        frame.size.width = min(frame.width, area.width)
        frame.size.height = min(frame.height, area.height)
        frame.origin.x = min(max(frame.minX, area.minX), area.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, area.minY), area.maxY - frame.height)
        return frame
    }

    /// The same relative place and size on another display.
    static func carried(_ frame: CGRect, from old: CGRect, to new: CGRect) -> CGRect {
        guard old.width > 0, old.height > 0 else { return contained(frame, in: new) }
        let moved = CGRect(x: new.minX + (frame.minX - old.minX) / old.width * new.width, y: new.minY + (frame.minY - old.minY) / old.height * new.height,
                           width: frame.width / old.width * new.width, height: frame.height / old.height * new.height)
        return contained(moved.integral, in: new)
    }
}

/// Moves the front app's focused window through public Accessibility calls,
/// off the main thread with short timeouts. The usable area leaves out the
/// menu bar and Portside's dock.
@MainActor
final class WindowManager {
    /// Usable areas, left to right, in Accessibility coordinates.
    private let areas: @MainActor () -> [CGRect]
    private let frontmost: @MainActor () -> pid_t?
    private let worker = WindowMover()

    init(areas: @escaping @MainActor () -> [CGRect], frontmost: @escaping @MainActor () -> pid_t? = WindowManager.frontmostOther) {
        self.areas = areas
        self.frontmost = frontmost
    }

    nonisolated static func frontmostOther() -> pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app.processIdentifier
    }

    func place(_ placement: WindowPlacement) async -> Result<String?, CommandFailure> {
        guard let pid = frontmost() else { return .failure(CommandFailure(reason: "Click the window you want to move first.")) }
        let problem = await worker.place(placement, pid: pid, areas: areas())
        return problem.map { .failure(CommandFailure(reason: $0)) } ?? .success(nil)
    }

    /// AppKit rectangles (bottom-left origin) as Accessibility ones.
    static func accessibilityRect(_ rect: NSRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// The Accessibility side, confined to `queue`.
private final class WindowMover: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.james.portside.windowmanager", qos: .userInteractive)
    /// Where a window was before the first placement, and where it was put.
    /// A window the person moved since starts over.
    private var remembered: [AXElementKey: (original: CGRect, placed: CGRect)] = [:]
    private static let memoryLimit = 100

    func place(_ placement: WindowPlacement, pid: pid_t, areas: [CGRect]) async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.run(placement, pid: pid, areas: areas)) }
        }
    }

    private func run(_ placement: WindowPlacement, pid: pid_t, areas: [CGRect]) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXWindowSource.axTimeout)
        guard let window = Self.window(of: app) else { return "That app has no window to move." }
        AXUIElementSetMessagingTimeout(window, AXWindowSource.axTimeout)
        let isFull = (Self.value(window, "AXFullScreen") as? NSNumber)?.boolValue ?? false
        if placement == .fullScreen {
            let done = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, (isFull ? kCFBooleanFalse : kCFBooleanTrue)!)
            return done == .success ? nil : "This window has no full screen."
        }
        guard !isFull else { return "Leave full screen first." }
        guard let frame = Self.frame(window), let index = Self.display(of: frame, in: areas) else { return "That window did not answer." }
        let key = AXElementKey(element: window)
        let memory = remembered[key].flatMap { Self.near($0.placed, frame) ? $0 : nil }
        let target: CGRect
        switch placement {
        case .restore:
            guard let memory else { return "Portside has not moved this window." }
            target = memory.original
        case .nextDisplay, .previousDisplay:
            guard areas.count > 1 else { return "There is only one display." }
            let next = (index + (placement == .nextDisplay ? 1 : areas.count - 1)) % areas.count
            target = WindowPlacement.carried(frame, from: areas[index], to: areas[next])
        default:
            guard let frame = placement.frame(for: frame, in: areas[index]) else { return "That window did not answer." }
            target = frame
        }
        // Size, move, size: a move to a smaller place can be refused at the
        // old size, and a size can be cut off by the old display's edge.
        Self.set(window, size: target.size)
        Self.set(window, position: target.origin)
        Self.set(window, size: target.size)
        guard let placed = Self.frame(window) else { return "That window did not answer." }
        if placement == .restore {
            remembered[key] = nil
        } else {
            if remembered.count >= Self.memoryLimit { remembered.removeAll() }
            remembered[key] = (memory?.original ?? frame, placed)
        }
        // Apps may keep a minimum size, but one that ignored everything refused.
        if Self.near(placed, frame), !Self.near(target, frame) { return "That window cannot be moved." }
        return nil
    }

    private static func window(of app: AXUIElement) -> AXUIElement? {
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let found = value(app, name), CFGetTypeID(found) == AXUIElementGetTypeID() { return (found as! AXUIElement) }
        }
        return nil
    }

    /// The display holding most of the window, else the nearest.
    private static func display(of frame: CGRect, in areas: [CGRect]) -> Int? {
        func overlap(_ area: CGRect) -> CGFloat {
            let shared = area.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let best = areas.indices.max(by: { overlap(areas[$0]) < overlap(areas[$1]) }) else { return nil }
        if overlap(areas[best]) > 0 { return best }
        return areas.indices.min { hypot(areas[$0].midX - frame.midX, areas[$0].midY - frame.midY) < hypot(areas[$1].midX - frame.midX, areas[$1].midY - frame.midY) }
    }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var found: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &found) == .success ? found : nil
    }

    private static func frame(_ window: AXUIElement) -> CGRect? {
        guard let p = value(window, kAXPositionAttribute), let s = value(window, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func set(_ window: AXUIElement, size: CGSize) {
        var size = size
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) }
    }

    private static func set(_ window: AXUIElement, position: CGPoint) {
        var position = position
        if let value = AXValueCreate(.cgPoint, &position) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) }
    }
}

/// The optional `windowManager` module: one command per placement. Off by
/// default; needs Accessibility and Command Center.
@MainActor
final class WindowManagerModule: PortsideModule {
    static let moduleID = ModuleID("windowManager")!

    let id = WindowManagerModule.moduleID
    let title = "Window Layouts"
    let summary = "Move and resize the window you are in: halves, thirds, next display."
    let fallback = "Windows stay where you put them."
    let dependencies: [ModuleDependency] = [.module(CommandCenterModule.moduleID), .permission(.accessibility)]

    private let manager: WindowManager

    init(manager: WindowManager) { self.manager = manager }

    func commands() -> [CommandDescriptor] {
        WindowPlacement.allCases.map { placement in
            CommandDescriptor(
                id: CommandID("windowManager.\(placement.rawValue)")!, title: placement.title,
                keywords: ["window", "layout", "resize", "snap", "tile"], symbolName: placement.symbol,
                group: "Window", requiredPermissions: [.accessibility]
            ) { [manager] _ in await manager.place(placement) }
        }
    }

    func start(_ context: ModuleContext) throws {}
}
