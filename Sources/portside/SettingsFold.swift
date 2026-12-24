import SwiftUI

/// A folded group of detail settings. The header row names what is inside
/// and shows the current values, so a pane can be read without opening
/// anything; the controls are listed under it only when opened. Starts
/// closed, and opens itself when Settings search lands on it (its title is
/// its search anchor). Use inside a Form section, one after another.
struct SettingsFold<Content: View>: View {
    let title: String
    let symbol: String
    let summary: String
    var anchors: [String] = []
    /// Open state held by the caller (one open fold at a time); nil keeps
    /// it here.
    var isOpen: Binding<Bool>?
    @ViewBuilder let content: () -> Content
    @State private var open = false

    init(_ title: String, symbol: String, summary: String, anchors: [String] = [], isOpen: Binding<Bool>? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.symbol = symbol
        self.summary = summary
        self.anchors = anchors
        self.isOpen = isOpen
        self.content = content
    }

    var body: some View {
        let open = isOpen ?? $open
        Group {
            SettingsFoldRow(title, symbol: symbol, summary: summary, anchors: anchors, animated: true, open: open)
            if open.wrappedValue { content() }
        }
    }
}

/// A fold's header row alone, for a fold whose contents are whole sections
/// (the caller shows them while `open`). Not animated by default: a grouped
/// Form that inserts whole sections inside an animation leaves their rows
/// and footers undrawn on macOS, so only the headers show.
struct SettingsFoldRow: View {
    let title: String
    let symbol: String
    let summary: String
    /// Search anchors inside the fold that should open it too.
    var anchors: [String] = []
    var animated = false
    @Binding var open: Bool
    @Environment(\.settingsHighlight) private var highlight

    init(_ title: String, symbol: String, summary: String, anchors: [String] = [], animated: Bool = false, open: Binding<Bool>) {
        self.title = title
        self.symbol = symbol
        self.summary = summary
        self.anchors = anchors
        self.animated = animated
        _open = open
    }

    private func opens(_ name: String?) -> Bool { name.map { $0 == title || anchors.contains($0) } ?? false }

    var body: some View {
        Button {
            if animated { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } else { open.toggle() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    // Heavier while open, so it reads as the heading of the rows under it.
                    Text(title).fontWeight(open ? .semibold : .regular)
                    if !summary.isEmpty {
                        Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .animation(.easeOut(duration: 0.15), value: open)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsAnchor(title)
        .accessibilityLabel(summary.isEmpty ? title : "\(title), \(summary)")
        .accessibilityHint(open ? "Hides these settings" : "Shows these settings")
        .onAppear {
            if opens(highlight) { open = true }
            #if DEBUG
            // Screenshots: `PORTSIDE_SETTINGS_OPEN=Speed`, or `all`.
            if let name = ProcessInfo.processInfo.environment["PORTSIDE_SETTINGS_OPEN"], name == "all" || name == title { open = true }
            #endif
        }
        .onChange(of: highlight) { _, name in if opens(name) { open = true } }
    }
}

/// "On" items joined for a fold summary: "Camera, Microphone", or `none`.
func settingsList(_ items: [(String, Bool)], none: String = "Off") -> String {
    let on = items.filter(\.1).map(\.0)
    return on.isEmpty ? none : on.joined(separator: ", ")
}

/// A short time in seconds, as people say it: "0.15 s", "Instant".
func settingsSeconds(_ seconds: Double) -> String {
    seconds < 0.005 ? "Instant" : "\(seconds.formatted(.number.precision(.fractionLength(0...2)))) s"
}
