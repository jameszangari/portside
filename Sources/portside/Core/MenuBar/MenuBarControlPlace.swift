import Foundation

/// Keeps Portside's menu bar icon at the left end of the icons when hiding by
/// app: the name and position it asks macOS for, and whether it is there now.
enum MenuBarControlPlace {
    static let key = "menuBarIcon.generation"

    /// What to install the icon with. A bigger position sits further left;
    /// macOS's own are the distance from the right edge, so none come close.
    static func saved(_ defaults: UserDefaults = .standard) -> (name: String, position: Double) {
        let generation = max(defaults.integer(forKey: key), 0)
        return (name(generation), 10_000 + Double(generation))
    }

    /// Moves on to a name macOS has no saved place for.
    static func advance(_ defaults: UserDefaults = .standard) {
        let generation = max(defaults.integer(forKey: key), 0)
        for kind in ["Preferred Position", "VisibleCC", "Visible"] {
            defaults.removeObject(forKey: "NSStatusItem \(kind) \(name(generation))")
        }
        defaults.set(generation + 1, forKey: key)
    }

    private static func name(_ generation: Int) -> String {
        generation == 0 ? "PortsideMenuBarIcon" : "PortsideMenuBarIcon-\(generation)"
    }

    /// Something is drawn left of the icon on its display. Nil when the icon
    /// cannot be found among what macOS draws. Frames are in Accessibility
    /// coordinates.
    static func isCrowded(control: CGRect, items: [MenuBarDrawnOwners.Item], display: ClosedRange<Double>, own: pid_t) -> Bool? {
        // Every display draws its own copy of the bar, and Apple's "more
        // items" chevron and Live Activities go left of everything.
        let row = items.filter {
            !$0.frame.isEmpty && !$0.isOverflowControl && $0.identifier?.hasPrefix("live-activity") != true && display.contains($0.frame.midX) && abs($0.frame.midY - control.midY) < 20
        }
        guard let icon = row.filter({ $0.pid == own }).min(by: { abs($0.frame.midX - control.midX) < abs($1.frame.midX - control.midX) }),
              abs(icon.frame.midX - control.midX) < 12 else { return nil }
        return row.contains { $0.frame.minX < icon.frame.minX - 1 }
    }
}
