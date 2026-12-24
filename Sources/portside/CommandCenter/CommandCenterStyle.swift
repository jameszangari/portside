import AppKit
import SwiftUI

/// Which of Portside's looks Command Center wears.
enum CommandCenterStyle: String, Codable, CaseIterable, Sendable {
    case dock, menuBar, system

    var title: String {
        switch self {
        case .dock: return "Match Dock"
        case .menuBar: return "Match Menu Bar"
        case .system: return "System"
        }
    }

    static let largestCorner: CGFloat = 28

    /// The background to draw, nil for plain system glass. A menu bar without
    /// a shape has no background to share, so that is system glass too.
    func look(dock: DockLook, menuBar: MenuBarLook) -> DockLook? {
        var look: DockLook
        switch self {
        case .dock: look = dock
        case .menuBar:
            guard menuBar.shape != .none else { return nil }
            look = dock
            look.background = menuBar.background
            look.cornerRadius = menuBar.cornerRadius
        case .system: return nil
        }
        look.cornerRadius = min(look.cornerRadius, Self.largestCorner)
        // The panel opens over other windows: a see-through color needs a blur
        // or their text shows between the results.
        if look.background.style == .solid, look.background.solid.opacity < 0.95 { look.background.solid.blur = true }
        return look
    }
}

/// The panel's background: the shared Dock background with the shade the
/// group and stack grids put under their text, or system glass.
struct CommandCenterBackground: ViewModifier {
    let look: DockLook?

    static func cornerRadius(_ look: DockLook?) -> CGFloat { look?.cornerRadius ?? CommandCenterLayout.cornerRadius }

    func body(content: Content) -> some View {
        if let look {
            content.dockTextScrim(look).dockBackground(look)
        } else {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: CommandCenterLayout.cornerRadius, style: .continuous))
        }
    }
}

// MARK: - Hover

/// What the pointer is on. Kept apart from the selection, so the keyboard
/// keeps its place, and shown only once the pointer moves: a panel or a new
/// result that appears under a resting pointer is not lit up.
@MainActor
final class CommandCenterHover: ObservableObject {
    @Published private(set) var target: String?
    private var rest: NSPoint?
    private let pointer: () -> NSPoint

    init(pointer: @escaping () -> NSPoint = { NSEvent.mouseLocation }) { self.pointer = pointer }

    /// The panel opened or a key was pressed.
    func settle() {
        rest = pointer()
        if target != nil { target = nil }
    }

    func over(_ id: String) {
        guard target != id, pointer() != rest else { return }
        rest = nil
        target = id
    }

    func left(_ id: String) {
        if target == id { target = nil }
    }

    #if DEBUG
    func show(_ id: String?) { target = id }
    #endif
}

/// Selected, hovered and pressed fills for everything clickable in the panel.
struct CommandCenterButtonStyle: ButtonStyle {
    var isSelected = false
    let isHovered: Bool
    var cornerRadius: CGFloat = 9
    /// Fill at rest (the calculator's card).
    var resting = 0.0

    static func fill(selected: Bool, hovered: Bool, pressed: Bool, resting: Double = 0) -> Double {
        if pressed { return 0.2 }
        if selected { return hovered ? 0.16 : 0.12 }
        return hovered ? resting + 0.07 : resting
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(Self.fill(selected: isSelected, hovered: isHovered, pressed: configuration.isPressed, resting: resting)))
            )
            .contentShape(Rectangle())
    }
}

extension View {
    func commandCenterHover(_ hover: CommandCenterHover, _ id: String) -> some View {
        onContinuousHover { phase in
            switch phase {
            case .active: hover.over(id)
            case .ended: hover.left(id)
            }
        }
    }
}

/// A small button in the header or footer.
struct CommandCenterBarButton<Label: View>: View {
    @ObservedObject var hover: CommandCenterHover
    let id: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label().padding(.horizontal, 6).frame(height: 24)
        }
        .buttonStyle(CommandCenterButtonStyle(isHovered: hover.target == id, cornerRadius: 6))
        .focusable(false)
        .commandCenterHover(hover, id)
    }
}
