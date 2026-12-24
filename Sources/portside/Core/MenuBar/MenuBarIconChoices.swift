import AppKit

/// An icon suggested for Portside's menu bar control: one symbol while the
/// items are hidden and one while they show, so the icon tells you which.
struct MenuBarIconChoice: Identifiable, Equatable {
    let title: String
    let hidden: String
    let shown: String
    var id: String { hidden }

    struct Group: Identifiable {
        let title: String
        let choices: [MenuBarIconChoice]
        var id: String { title }
    }

    init(_ title: String, _ hidden: String, _ shown: String) {
        self.title = title
        self.hidden = hidden
        self.shown = shown
    }

    /// Eight to a group, one row each in the picker. All are in macOS 14.
    static let groups: [Group] = [
        Group(title: "Open and close", choices: [
            .init("Eye", "eye.slash", "eye"),
            .init("Curtains", "curtains.closed", "curtains.open"),
            .init("Blinds", "blinds.vertical.closed", "blinds.vertical.open"),
            .init("Door", "door.left.hand.closed", "door.left.hand.open"),
            .init("Light switch", "lightswitch.off", "lightswitch.on"),
            .init("Padlock", "lock", "lock.open"),
            .init("Moon and sun", "moon", "sun.max"),
            .init("Masks", "theatermasks", "theatermasks.fill"),
        ]),
        Group(title: "Arrows", choices: [
            .init("Arrow", "chevron.left", "chevron.right"),
            .init("Double arrow", "chevron.left.2", "chevron.right.2"),
            .init("Slim arrow", "chevron.compact.left", "chevron.compact.right"),
            .init("Down arrow", "chevron.down", "chevron.up"),
            .init("Arrow in a circle", "chevron.left.circle", "chevron.right.circle.fill"),
            .init("Triangle", "arrowtriangle.left.fill", "arrowtriangle.right.fill"),
            .init("Arrow to the edge", "arrow.left.to.line", "arrow.right.to.line"),
            .init("Expand", "arrow.up.left.and.arrow.down.right", "arrow.down.right.and.arrow.up.left"),
        ]),
        Group(title: "Storage", choices: [
            .init("Tray", "tray", "tray.full"),
            .init("Drawers", "tray.2", "tray.2.fill"),
            .init("Archive box", "archivebox", "archivebox.fill"),
            .init("Package", "shippingbox", "shippingbox.fill"),
            .init("Cabinet", "cabinet", "cabinet.fill"),
            .init("Stack", "square.stack", "square.stack.fill"),
            .init("Layers", "square.stack.3d.up", "square.stack.3d.up.fill"),
            .init("Menu bar", "menubar.arrow.up.rectangle", "menubar.arrow.down.rectangle"),
        ]),
        Group(title: "Simple", choices: [
            .init("Dots", "ellipsis", "ellipsis"),
            .init("Dots in a circle", "ellipsis.circle", "ellipsis.circle.fill"),
            .init("Lines", "line.3.horizontal", "line.3.horizontal"),
            .init("Circle", "circle", "circle.fill"),
            .init("Dotted circle", "circle.dotted", "circle"),
            .init("Diamond", "diamond", "diamond.fill"),
            .init("Squares", "square.grid.2x2", "square.grid.2x2.fill"),
            .init("Dot grid", "circle.grid.3x3", "circle.grid.3x3.fill"),
        ]),
    ]

    static let all = groups.flatMap(\.choices)
    private static let byHidden = Dictionary(uniqueKeysWithValues: all.map { ($0.hidden, $0) })

    static func choice(for symbol: String) -> MenuBarIconChoice? { byHidden[symbol] }

    /// Suggestions whose name matches, then the rest of the catalog.
    static func search(_ query: String, catalog: [String]) -> [String] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return catalog }
        let named = all.filter { $0.title.localizedCaseInsensitiveContains(query) }.map(\.hidden)
        return named + catalog.filter { !named.contains($0) }
    }
}

extension MenuBarLook {
    /// The symbol to mark as picked. Icons saved by name in earlier builds
    /// match their suggestion. Nil with an image or no icon.
    var pickedSymbol: String? {
        controlIcon == .symbol ? customSymbol : controlIcon.symbol(hidden: true)
    }
}
