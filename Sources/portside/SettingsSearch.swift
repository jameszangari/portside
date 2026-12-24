import SwiftUI

/// One row of Settings search: a control or section, the pane it lives in,
/// and the section header to scroll to (a `.settingsAnchor`), if any.
struct SettingsSearchEntry: Identifiable, Equatable {
    let tab: SettingsTab
    let section: String?
    let title: String
    let keywords: String

    init(_ tab: SettingsTab, _ section: String?, _ title: String, _ keywords: String) {
        self.tab = tab
        self.section = section
        self.title = title
        self.keywords = keywords
    }

    var id: String { "\(tab.rawValue)|\(section ?? "")|\(title)" }

    /// Where it is, for the result's second line.
    var path: String {
        guard let section, section != title else { return tab.title }
        return "\(tab.title) > \(section)"
    }
}

/// The Settings search index. Hand-kept so results use the words people look
/// for; `SettingsSearchTests` checks every section still has its anchor.
enum SettingsSearch {
    static let limit = 40

    /// Every word must match somewhere. Title hits outrank the rest, and
    /// matches at the start of a word outrank matches inside one.
    static func results(_ query: String, in entries: [SettingsSearchEntry] = SettingsSearch.entries) -> [SettingsSearchEntry] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let scored: [(score: Int, entry: SettingsSearchEntry)] = entries.compactMap { entry in
            let title = entry.title.lowercased()
            let rest = "\(entry.section ?? "") \(entry.tab.title) \(entry.keywords)".lowercased()
            var total = 0
            for word in words {
                if title.hasPrefix(word) {
                    total += 0
                } else if title.split(separator: " ").contains(where: { $0.hasPrefix(word) }) {
                    total += 1
                } else if title.contains(word) {
                    total += 2
                } else if rest.contains(word) {
                    total += 4
                } else {
                    return nil
                }
            }
            return (total, entry)
        }
        return scored.sorted { ($0.score, $0.entry.title) < ($1.score, $1.entry.title) }.prefix(limit).map(\.entry)
    }

    static let entries: [SettingsSearchEntry] = [
        .init(.dock, "Layout", "Position", "left right bottom edge layout"),
        .init(.dock, "Layout", "Dock preview", "picture"),
        .init(.dock, "Layout", "Show Trash", "bin dock"),
        .init(.dock, "Auto-hide", "Hide dock automatically", "autohide auto-hide"),
        .init(.dock, "Speed", "Speed", "motion timing reset"),
        .init(.dock, "Speed", "Wait before showing", "reveal delay timing speed auto-hide"),
        .init(.dock, "Speed", "Wait before hiding", "hide delay timing speed auto-hide"),
        .init(.dock, "Speed", "Slide time", "animation duration motion"),
        .init(.dock, "Speed", "Bounce icons while apps open", "animate opening applications launch"),
        .init(.dock, "Apps", "Mark open apps", "show indicators for open applications running dots"),
        .init(.dock, "Apps", "Show recent apps", "suggested dock"),
        .init(.dock, "Apps", "Fade hidden apps", "make translucent transparent"),
        .init(.dock, "Activity Icons", "Activity Icons", "camera microphone audio sound working"),
        .init(.appearance, "Size", "Icon size", "bigger smaller"),
        .init(.appearance, "Size", "Space between icons", "icon gap spacing padding"),
        .init(.appearance, "Size", "Magnification", "zoom enlarge"),
        .init(.appearance, "Size", "Size under the pointer", "magnified zoom enlarge"),
        .init(.appearance, "Icon style", "Icon style", "icons original match macos dark clear tinted"),
        .init(.appearance, "Portside style", "Portside style", "theme look appearance match dock menu bar everywhere"),
        .init(.appearance, "Portside style", "Corner radius", "round rounded"),
        .init(.appearance, "Portside style", "Background", "dock glass liquid frosted solid color gradient blur"),
        .init(.appearance, "Portside style", "Right-click menus", "context menu style background"),
        .init(.appearance, "Portside style", "Labels", "hover text pill tooltip bubble name"),
        .init(.appearance, "Portside style", "Command Center style", "look glass background theme color corners"),
        .init(.appearance, "Portside style", "App Switcher style", "look glass background theme color"),
        .init(.appearance, "Portside style", "Portside Bar look", "custom system theme background color"),
        .init(.appearance, "Portside style", "Menu bar color", "tint gradient glass frosted border corner radius opacity background"),
        .init(.appearance, "Badges", "Show notification badges", "notification count red"),
        .init(.appearance, "Badges", "Badge color", "notification count red"),
        .init(.widgets, nil, "Widgets", "clock calendar weather system stats cpu ram memory battery now playing usage"),
        .init(.widgets, "AI plans to show", "AI plans to show", "usage providers claude codex copilot"),
        .init(.widgets, "AI plans to show", "Ask the Copilot command line tool", "allow cli quota checks"),
        .init(.widgets, "Connect your agents", "Connect your agents", "agent hooks install remove claude codex"),
        .init(.groups, "Groups", "Groups", "app folders stacks"),
        .init(.groups, "Opening", "Open groups when you point at them", "hover delay close grace"),
        .init(.commandCenter, "Shortcut", "Command Center shortcut", "hotkey keyboard keybinding launcher"),
        .init(.commandCenter, "Favorites, aliases and shortcuts", "Favorites, aliases and shortcuts", "pin star short name hotkey keyboard hide result"),
        .init(.commandCenter, "Return key and web search", "Paste with Return", "enter copy clipboard snippet emoji"),
        .init(.commandCenter, "Return key and web search", "Search the web with", "google duckduckgo bing kagi engine"),
        .init(.commandCenter, "What it can find", "Open windows, app menus and schedule", "calendar meeting events tabs menu items currency rates convert money"),
        .init(.commandCenter, "Window layouts", "Window layouts", "snap tile halves thirds resize move rectangle magnet window manager"),
        .init(.commandCenter, "Script commands", "Script commands", "raycast bash shell python run"),
        .init(.commandCenter, "Snippets", "Snippet keywords", "expand text expansion abbreviation autotext"),
        .init(.commandCenter, "Clipboard History", "Keep images and files too", "copied pictures screenshots"),
        .init(.commandCenter, "What it can find", "What it can find", "search sources files shortcuts menu bar items local servers ports"),
        .init(.commandCenter, "Quicklinks", "Quicklinks", "add url links web"),
        .init(.commandCenter, "Snippets", "Snippets", "add text copy"),
        .init(.commandCenter, "Searchable folders", "Searchable folders", "add folder files refresh index"),
        .init(.commandCenter, "Learned order", "Learned order", "search history clear privacy"),
        .init(.commandCenter, "Clipboard History", "Clipboard History", "copy paste history"),
        .init(.commandCenter, "Clipboard History", "Pause clipboard history", "privacy copy paste history"),
        .init(.commandCenter, "Clipboard History", "Keep what I copy for", "expire delete"),
        .init(.commandCenter, "Clipboard History", "Skip an App…", "exclude privacy password"),
        .init(.commandCenter, "Clipboard History", "Clear History…", "delete"),
        .init(.commandCenter, "Local AI", "Local AI", "intelligence model on-device"),
        .init(.switcher, nil, "App Switcher", "cmd tab option tab windows"),
        .init(.switcher, "Shortcut", "App Switcher shortcut", "hotkey keyboard keybinding"),
        .init(.switcher, "Options", "Show a picture of each window", "previews screenshot screen recording"),
        .init(.switcher, "Options", "Find a window by typing its title", "search titles slash"),
        .init(.menuBar, "Visible", "Visible items", "always show pinned menu bar arrange drag order move"),
        .init(.menuBar, "Hidden", "Hidden items", "shelf arrange drag sections"),
        .init(.menuBar, "Always Hidden", "Always Hidden items", "double-click option-click secret stats"),
        .init(.menuBar, "Visible", "Time Machine", "cannot hide apple system siri"),
        .init(.menuBar, "Show hidden items", "In the Portside Bar", "panel custom bar overflow bartender thaw"),
        .init(.menuBar, "Show hidden items", "Portside Bar position", "left right pointer under icon where opens"),
        .init(.menuBar, "Open with", "Click anywhere on the menu bar", "empty notch reveal"),
        .init(.menuBar, "Open with", "Scroll on the menu bar", "swipe wheel"),
        .init(.menuBar, "Open with", "Hover over the menu bar", "pointer rest"),
        .init(.menuBar, "Hide again", "Smart hide again", "rehide auto timer switch apps delay"),
        .init(.menuBar, "Icons", "Menu bar icon", "eye arrow chevron dots curtains door symbol upload image custom remove grid"),
        .init(.menuBar, "Portside Bar", "Portside Bar icon size", "bigger smaller"),
        .init(.menuBar, "Menu bar shape", "Pills around items", "shape full notch split rounded theme color"),
        .init(.menuBar, "Menu bar shape", "Menu bar shadow", "shape"),
        .init(.menuBar, "While music plays", "Menu bar shape while music plays", "override playing song audio switch pills full notch"),
        .init(.menuBar, "Background while music plays", "Menu bar look while music plays", "override playing song border rim background color glass corner radius shadow"),
        .init(.menuBar, "Music visualizer", "Music visualizer", "music audio visualizer spectrum equalizer bars wave glow animate menu bar background now playing album color"),
        .init(.menuBar, "Live Activities", "Live Activities", "iphone mac dynamic island widgets continuity"),
        .init(.menuBar, "Live Activities", "Live Activities from iPhone", "continuity mirroring phone"),
        .init(.menuBar, "Live Activities", "Keep Live Activities showing", "native standard hiding method sports"),
        .init(.menuBar, "Profiles", "Menu bar profiles", "display monitor save switch"),
        .init(.menuBar, "Groups", "Menu bar groups", "folder named"),
        .init(.menuBar, "Advanced", "How icons are hidden", "native hiding control center method standard"),
        .init(.menuBar, "Advanced", "Put icons in order without moving the pointer", "restore grant file access position"),
        .init(.notch, "Top Notch", "Top Notch", "island agents agent notch shelf top shelf dynamic island hover card enable preview"),
        .init(.notch, "Strip", "Strip", "order priority meeting music agents width compact size"),
        .init(.notch, "Shelf", "Shelf", "tabs pages order opens on first tab last used widgets page left right slots agent card latest all"),
        .init(.notch, "Alerts", "Alerts", "meeting soon timer battery low charging airpods beats headphones live levels bluetooth rain snow weather agent finished"),
        .init(.notch, "Music", "Music", "show music now playing media album art vinyl seek tint album colors paused song banner"),
        .init(.notch, "Agents", "Hide finished after", "dismiss done completed sessions minutes"),
        .init(.notch, "Agents", "Agents", "claude codex opencode cursor copilot chatgpt bionic lm studio filter finished sessions project provider terminal time plan usage close after opening"),
        .init(.notch, "Files", "Files", "drop files tray airdrop hold keep for hour day week remove after dragging out"),
        .init(.notch, "Keyboard shortcuts", "Keyboard shortcuts", "hotkeys hotkey shortcut open close shelf files clipboard search toggle"),
        .init(.notch, "Volume and brightness", "Volume and brightness", "hud volume brightness level indicator keys sound mute display replace macos osd accessibility"),
        .init(.notch, "Look and feel", "Look and feel", "appearance height corner radius opacity shadow border accent color provider colors text size card width spacing hover delay collapse delay haptics animate"),
        .init(.notch, "Displays", "Displays", "primary all displays focused you're using external monitor"),
        .init(.notch, "Displays", "Show in full screen", "fullscreen hide spaces"),
        .init(.general, "Updates", "Updates", "upgrade version"),
        .init(.general, "Startup", "Open at login", "startup launch"),
        .init(.general, "App icon", "App icon", "icon navy dark light system logo appearance"),
        .init(.general, "Settings at launch", "Open Settings when Portside launches", "startup"),
        .init(.general, "Keyboard", "Shortcut to open Settings", "keyboard hotkey"),
        .init(.general, "Automatic updates", "Check for updates automatically", "upgrade version"),
        .init(.general, "Diagnostics", "Copy Diagnostics", "bug report support debug latency"),
        .init(.general, "Debug Report", "Export Debug Report", "logs dump zip macOS version menu bar private api support"),
        .init(.general, "macOS Dock", "Hide the macOS Dock", "native"),
        .init(.general, "Import", "Import", "migrate native"),
        .init(.general, "Import", "Import from macOS Dock...", "migrate native"),
        .init(.general, "Import", "Undo last import", "migrate native"),
        .init(.general, "Restricted mode", "Restricted mode", "work mac company school managed"),
        .init(.general, "Permissions", "Permissions", "accessibility privacy"),
        .init(.general, "Permissions", "Accessibility permission", "privacy grant"),
        .init(.general, "Permissions", "Full Disk Access", "privacy grant"),
        .init(.general, "Reset All Permissions", "Reset All Permissions", "privacy tcc tccutil clear stale grant"),
    ]
}

private struct SettingsHighlightKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// The section header a search just landed on.
    var settingsHighlight: String? {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }
}

private struct OpenPortsideStyleKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    /// Goes to Appearance > Portside style.
    var openPortsideStyle: () -> Void {
        get { self[OpenPortsideStyleKey.self] }
        set { self[OpenPortsideStyleKey.self] = newValue }
    }
}

private struct SettingsAnchor: ViewModifier {
    let name: String
    @Environment(\.settingsHighlight) private var highlight

    func body(content: Content) -> some View {
        content
            .id(name)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(highlight == name ? 0.35 : 0)))
            .padding(.horizontal, -6).padding(.vertical, -2)
            .animation(.easeOut(duration: 0.25), value: highlight)
    }
}

extension View {
    /// Marks a section header as a place Settings search can scroll to.
    func settingsAnchor(_ name: String) -> some View { modifier(SettingsAnchor(name: name)) }
}
