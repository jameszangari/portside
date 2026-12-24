import UniformTypeIdentifiers
import SwiftUI

// Settings panes for the tools that used to share General and Integrations:
// Command Center, App Switcher and Menu Bar. Each opens with a preview, then
// its controls. Each pane also holds the switches for its own modules, so
// nothing about a tool is scattered into a separate Integrations pane.

// MARK: - Command Center

struct CommandCenterSettings: View {
    @ObservedObject var dockModel: DockModel
    @ObservedObject var integrations: IntegrationSettings
    @ObservedObject private var status = CommandCenterStatus.shared
    @ObservedObject private var switcherStatus = SwitcherStatus.shared
    @ObservedObject private var personal = CommandCenterPersonalStore.shared

    /// Why the shortcut may not fire: a Portside or enabled macOS shortcut on
    /// the same keys, or macOS refusing the registration. Read only; nothing
    /// here changes another shortcut.
    private var warning: String? {
        guard let chord = dockModel.commandCenterHotkey else { return nil }
        let portside: [(name: String, chord: HotkeyChord?)] = [
            ("Open Settings", dockModel.settingsHotkey),
            ("dock hiding", .dockHiding),
            ("App Switcher", switcherStatus.isEnabled ? dockModel.switcherHotkey : nil),
        ]
        return HotkeyConflicts.conflict(for: chord, system: HotkeyConflicts.systemHotkeys(), portside: portside)
            ?? (status.isEnabled ? status.hotkeyFailure : nil)
    }

    var body: some View {
        Form {
            Section {
                ModuleRows(integrations: integrations, ids: [CommandCenterModule.moduleID])
                CommandCenterLauncherPreviewCard(shortcut: dockModel.commandCenterHotkey?.displayString, look: look(personal.value.style))
                HotkeyRecorderButton(
                    title: "Shortcut",
                    chord: dockModel.commandCenterHotkey,
                    defaultChord: .commandCenterDefault,
                    onChange: { dockModel.setCommandCenterHotkey($0) }
                )
                .settingsAnchor("Shortcut")
                if status.isEnabled, let warning {
                    Label {
                        Text(warning).helperStyle()
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Things to try typing")
                    SettingsKeyHints(hints: [
                        ("mail", "Opens an app"), ("12% of 80", "Works it out"),
                        ("5 mi in km", "Converts it"), ("time in tokyo", "Looks at the clock there"),
                        ("define calm", "Looks it up"), ("emoji heart", "Copies an emoji"),
                        ("volume 40", "Sets the volume"), ("lock", "Locks your Mac"),
                        ("⌘K", "More to do with a result"), ("⌘D", "Keeps it at the top"),
                    ])
                }
            }

            Section {
                SettingsFold("Favorites, aliases and shortcuts", symbol: "star", summary: personalSummary) {
                    CommandCenterPersonalRows(store: personal) { chord in portsideShortcuts.first { $0.chord == chord }?.name }
                }
                SettingsFold("Command Center style", symbol: "paintbrush", summary: personal.value.style.title) {
                    SettingsChoiceCards(selection: Binding(get: { personal.value.style }, set: { personal.setStyle($0) }), choices: CommandCenterStyle.allCases.map { ($0, $0.title) }, columns: 3) {
                        CommandCenterStylePicture(look: look($0))
                    }
                    Text(styleHelp).helperStyle()
                }
                SettingsFold("Return key and web search", symbol: "return", summary: returnSummary) {
                    CommandCenterReturnRows(store: personal)
                }
                SettingsFold("What it can find", symbol: "magnifyingglass", summary: sourcesSummary) {
                    Text("Apps, settings, commands, sums, units and emoji are always included. Add more here.").helperStyle()
                    ModuleRows(integrations: integrations, ids: Self.sources, symbols: Self.sourceSymbols)
                }
                SettingsFold("Window layouts", symbol: "rectangle.split.2x1", summary: rowState(WindowManagerModule.moduleID)) {
                    ModuleRows(integrations: integrations, ids: [WindowManagerModule.moduleID])
                    WindowLayoutsGuide()
                }
                CommandCenterLibraryFolds(dockModel: dockModel, integrations: integrations, history: CommandCenterHistory.shared, snippets: SnippetStore.shared, files: FileIndexService.shared)
                SettingsFold("Clipboard History", symbol: "doc.on.clipboard", summary: rowState(ClipboardModule.moduleID)) {
                    ModuleRows(integrations: integrations, ids: [ClipboardModule.moduleID])
                    ClipboardSettingsRows(service: ClipboardService.shared)
                }
                SettingsFold("Script commands", symbol: "terminal", summary: rowState(ScriptCommandsModule.moduleID)) {
                    ModuleRows(integrations: integrations, ids: [ScriptCommandsModule.moduleID])
                    ScriptCommandsRows(service: ScriptCommandsService.shared)
                }
                if let router = integrations.intelligence {
                    SettingsFold("Local AI", symbol: "cpu", summary: rowState(IntelligenceModule.moduleID)) {
                        ModuleRows(integrations: integrations, ids: [IntelligenceModule.moduleID])
                        if integrations.modules.first(where: { $0.id == IntelligenceModule.moduleID })?.isEnabled == true {
                            IntelligenceSettingsRows(router: router)
                        }
                    }
                }
            }
        }
        .keepsIntegrationsCurrent(integrations)
    }

    private var styleHelp: String {
        switch personal.value.style {
        case .dock: return "Uses your Dock's background and corners, and changes with them."
        case .menuBar where dockModel.menuBarTriggers.look.shape == .none:
            return "Your menu bar has no shape, so there is no background to match. Pick one in Menu Bar > Look."
        case .menuBar: return "Uses your menu bar's background and corners, and changes with them. A see-through color is blurred so results stay readable."
        case .system: return "Plain macOS glass, whatever the Dock and menu bar look like."
        }
    }

    private func look(_ style: CommandCenterStyle) -> DockLook? {
        style.look(dock: dockModel.look, menuBar: dockModel.menuBarTriggers.look)
    }

    private var returnSummary: String {
        let value = personal.value
        let search = value.webSearch == .off ? "web search off" : "web search with \(value.webSearch.title)"
        return (value.returnPastes ? "Return pastes" : "Return copies") + ", " + search
    }

    private var personalSummary: String {
        let value = personal.value
        let counts: [(count: Int, one: String, many: String)] = [
            (value.favorites.count, "favorite", "favorites"), (value.aliases.count, "alias", "aliases"),
            (value.hotkeys.count, "shortcut", "shortcuts"), (value.hidden.count, "hidden", "hidden"),
        ]
        let parts: [String] = counts.filter { $0.count > 0 }.map { "\($0.count) " + ($0.count == 1 ? $0.one : $0.many) }
        return parts.isEmpty ? "Pin, rename, or give anything its own keys" : parts.joined(separator: ", ")
    }

    private var portsideShortcuts: [(name: String, chord: HotkeyChord?)] {
        [
            ("Command Center", dockModel.commandCenterHotkey),
            ("Open Settings", dockModel.settingsHotkey),
            ("dock hiding", .dockHiding),
            ("App Switcher", switcherStatus.isEnabled ? dockModel.switcherHotkey : nil),
        ]
    }

    /// Clipboard History, Window Layouts, Script Commands and Snippet
    /// Keywords have their own places.
    static let sources = [
        OpenWindowsModule.moduleID, MenuCommandsModule.moduleID, ScheduleModule.moduleID, FilesModule.moduleID,
        ShortcutsModule.moduleID, MenuBarModule.moduleID, CurrencyRatesModule.moduleID, LocalServersModule.moduleID,
    ]
    private static let sourceSymbols: [ModuleID: String] = [
        OpenWindowsModule.moduleID: "macwindow", MenuCommandsModule.moduleID: "filemenu.and.selection",
        ScheduleModule.moduleID: "calendar", CurrencyRatesModule.moduleID: "dollarsign.arrow.circlepath",
        FilesModule.moduleID: "doc", ShortcutsModule.moduleID: "square.2.layers.3d",
        MenuBarModule.moduleID: "menubar.rectangle", LocalServersModule.moduleID: "server.rack",
    ]

    private var sourcesSummary: String {
        let on = integrations.modules.filter { Self.sources.contains($0.id) && $0.isEnabled }.map(\.title)
        return on.isEmpty ? "Apps, settings and commands" : "Apps, settings and commands, plus \(on.joined(separator: ", "))"
    }

    private func rowState(_ id: ModuleID) -> String {
        integrations.modules.first { $0.id == id }?.isEnabled == true ? "On" : "Off"
    }
}

// MARK: - App Switcher

struct AppSwitcherSettings: View {
    @ObservedObject var dockModel: DockModel
    @ObservedObject var integrations: IntegrationSettings
    @ObservedObject private var status = SwitcherStatus.shared
    @ObservedObject private var commandCenterStatus = CommandCenterStatus.shared

    /// Same read-only checks for the switcher's shortcut.
    private var warning: String? {
        guard let chord = dockModel.switcherHotkey else { return nil }
        let portside: [(name: String, chord: HotkeyChord?)] = [
            ("Open Settings", dockModel.settingsHotkey),
            ("dock hiding", .dockHiding),
            ("Command Center", commandCenterStatus.isEnabled ? dockModel.commandCenterHotkey : nil),
        ]
        return SwitcherShortcut.refusal(for: chord)
            ?? HotkeyConflicts.conflict(for: chord, system: HotkeyConflicts.systemHotkeys(), portside: portside)
            ?? (status.isEnabled ? status.hotkeyFailure : nil)
    }

    /// The shortcut's modifier alone ("⌥"), for the key hints.
    private var held: String {
        let text = dockModel.switcherHotkey?.displayString ?? SwitcherShortcut.defaultChord.displayString
        let modifiers = text.prefix { "⌃⌥⇧⌘".contains($0) }
        return modifiers.isEmpty ? "the shortcut" : String(modifiers)
    }

    var body: some View {
        Form {
            Section {
                ModuleRows(integrations: integrations, ids: [SwitcherModule.moduleID])
                SwitcherPreviewCard(mode: dockModel.switcherMode, previews: dockModel.switcherPreviews)
                Picker("Switch between", selection: Binding(
                    get: { dockModel.switcherMode },
                    set: { dockModel.setSwitcherMode($0) }
                )) {
                    Text("Apps").tag(SwitcherMode.apps)
                    Text("Windows").tag(SwitcherMode.windows)
                }
                .pickerStyle(.segmented)
                HotkeyRecorderButton(
                    title: "Shortcut",
                    chord: dockModel.switcherHotkey,
                    defaultChord: SwitcherShortcut.defaultChord,
                    refusal: SwitcherShortcut.refusal,
                    onChange: { dockModel.setSwitcherHotkey($0) }
                )
                .settingsAnchor("Shortcut")
                if status.isEnabled, let warning {
                    Label {
                        Text(warning).helperStyle()
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("While you hold \(held)")
                    SettingsKeyHints(hints: keyHints)
                }
            }

            Section(header: Text("Options").settingsAnchor("Options")) {
                Toggle(isOn: Binding(
                    get: { dockModel.switcherPreviews },
                    set: { dockModel.setSwitcherPreviews($0) }
                )) {
                    Text("Show a picture of each window")
                    Text("Instead of its app icon. Needs Screen Recording, in General > Permissions. No picture is kept.").helperStyle()
                }
                Toggle(isOn: Binding(
                    get: { dockModel.switcherTitleSearch },
                    set: { dockModel.setSwitcherTitleSearch($0) }
                )) {
                    Text("Find a window by typing its title")
                    Text("Press / while the switcher is open, then type.").helperStyle()
                }
                Text("Listing windows needs Accessibility, in General > Permissions. Windows on other Spaces may be missing.").helperStyle()
            }
        }
        .keepsIntegrationsCurrent(integrations)
    }

    private var keyHints: [(keys: String, meaning: String)] {
        var hints = [("Tab", "Next"), ("⇧ Tab", "Previous")]
        if dockModel.switcherMode == .apps { hints.append(("↓", "Pick one of the app's windows")) }
        if dockModel.switcherTitleSearch { hints.append(("/", "Search window titles")) }
        return hints + [("Let go", "Switch"), ("Esc", "Cancel")]
    }
}

// MARK: - Menu Bar

/// The Menu Bar pane's pages, picked from a bar at the top. Each page shows
/// its sections open, so nothing hides behind a fold.
enum MenuBarPage: String, CaseIterable, Identifiable {
    case layout, behavior, look, music, more
    var id: String { rawValue }
    var title: String {
        switch self {
        case .layout: "Layout"
        case .behavior: "Behavior"
        case .look: "Look"
        case .music: "Music"
        case .more: "More"
        }
    }

    /// The page a Settings search anchor is on, so a result opens it.
    static func page(for anchor: String) -> MenuBarPage? {
        switch anchor {
        case "Visible", "Hidden", "Always Hidden", "Off screen", "Profiles", "Groups": .layout
        case "Show hidden items", "Open with", "Hide again": .behavior
        case "Icons", "Portside Bar style", "Portside Bar background", "Menu bar shape", "Menu bar background", "Glass", "Border": .look
        case "While music plays", "Background while music plays", "Music visualizer": .music
        case "Live Activities", "Advanced": .more
        default: nil
        }
    }
}

/// The Menu Bar pane: the shelf switch, then pages for the layout editor,
/// how hidden items open and hide (Behavior), the menu bar's Look, what
/// changes while Music plays, and More. The last page is remembered;
/// a Settings search result opens the page it is on.
struct MenuBarSettings: View {
    @ObservedObject var dockModel: DockModel
    @ObservedObject var integrations: IntegrationSettings
    @AppStorage("settings.menuBarPage") private var pageName = MenuBarPage.layout.rawValue
    @Environment(\.settingsHighlight) private var highlight

    private var layoutRunning: Bool {
        integrations.modules.first { $0.id == MenuBarLayoutModule.moduleID }?.state == .running
    }

    /// One switch for the pane. On also turns on arranging, which the pages
    /// need; off leaves those choices alone.
    @ViewBuilder private var shelfSwitch: some View {
        if let row = integrations.modules.first(where: { $0.id == MenuBarShelfModule.moduleID }) {
            ModuleSettingsRow(row: row, title: "Hide menu bar icons") { on in
                for id in on ? MenuBarLayoutSetup.ids : [row.id] { integrations.setEnabled(on, for: id) }
            }
        }
    }

    private var page: Binding<MenuBarPage> {
        Binding(get: { MenuBarPage(rawValue: pageName) ?? .layout }, set: { pageName = $0.rawValue })
    }

    var body: some View {
        Form {
            Section { shelfSwitch }
            if let triggers = integrations.menuTriggers, triggers.isRunning || layoutRunning {
                Section {
                    Picker("Page", selection: page) {
                        ForEach(MenuBarPage.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                pageContent(page.wrappedValue, triggers: triggers)
            } else {
                MenuBarLayoutSetup(dockModel: dockModel, integrations: integrations)
            }
        }
        .keepsIntegrationsCurrent(integrations)
        .onChange(of: highlight, initial: true) { _, anchor in
            if let anchor, let found = MenuBarPage.page(for: anchor) { page.wrappedValue = found }
        }
    }

    @ViewBuilder
    private func pageContent(_ page: MenuBarPage, triggers: MenuBarTriggerService) -> some View {
        let hidesByMembership = integrations.menuLayout?.hidesByMembership ?? false
        switch page {
        case .layout:
            if layoutRunning, let layout = integrations.menuLayout {
                Section { MenuBarLivePreviewCard(settings: { var shown = dockModel.menuBarTriggers; shown.presentation = dockModel.menuBarPresentation; return shown }(), dock: dockModel.look) }
                MenuBarLayoutSection(service: layout)
                MenuBarProfilesSection(service: layout)
            } else {
                MenuBarLayoutSetup(dockModel: dockModel, integrations: integrations)
            }
        case .behavior:
            MenuBarTriggersSection(dockModel: dockModel, service: triggers, hidesByMembership: hidesByMembership)
        case .look:
            MenuBarLookSection(dockModel: dockModel, supportsPortsideBar: true)
        case .music:
            MenuBarWhilePlayingSection(dockModel: dockModel)
            MenuBarVisualizerSection(dockModel: dockModel)
        case .more:
            MenuBarLiveActivitiesSection(dockModel: dockModel, appList: integrations.menuFiles?.appList)
            if hidesByMembership {
                MenuBarAdvancedSection(dockModel: dockModel, service: triggers, files: integrations.menuFiles)
            }
        }
    }
}

/// Shown until the layout can run: what hiding does, and what is missing.
private struct MenuBarLayoutSetup: View {
    @ObservedObject var dockModel: DockModel
    @ObservedObject var integrations: IntegrationSettings

    static let ids = [MenuBarShelfModule.moduleID, MenuBarReorderModule.moduleID, MenuBarLayoutModule.moduleID]

    private func isOn(_ id: ModuleID) -> Bool { integrations.modules.first { $0.id == id }?.isEnabled == true }

    private var accessibilityAllowed: Bool {
        integrations.permissions.first { $0.scope == .accessibility }?.state == .granted
    }

    private var restricted: Bool {
        integrations.modules.contains { Self.ids.contains($0.id) && $0.isRestricted }
    }

    var body: some View {
        Section {
            MenuBarLivePreviewCard(settings: dockModel.menuBarTriggers, dock: dockModel.look)
            if !restricted, isOn(MenuBarShelfModule.moduleID) {
                if !Self.ids.allSatisfy(isOn) {
                    LabeledContent {
                        Button("Turn On") { for id in Self.ids { integrations.setEnabled(true, for: id) } }
                    } label: {
                        Text("Arrange icons by dragging")
                        Text("Choose what stays visible, what hides, and in which order.").helperStyle()
                    }
                }
                if !accessibilityAllowed {
                    LabeledContent {
                        Button("Open Accessibility Settings") { PermissionScope.accessibility.openPrivacyPane() }
                    } label: {
                        Text("Allow Accessibility")
                        Text("macOS needs your OK before Portside can move menu bar icons.").helperStyle()
                    }
                }
            }
        }
    }
}

/// Reveal and hide triggers and automatic rehide for the menu bar shelf.
struct MenuBarTriggersSection: View {
    @ObservedObject var dockModel: DockModel
    @ObservedObject var service: MenuBarTriggerService
    let hidesByMembership: Bool
    /// Which of its sections to show, so the pane can fold some away.
    var parts: Set<Part> = [.presentation, .openWith, .hideAgain]

    enum Part { case presentation, openWith, hideAgain }

    private var settings: MenuBarTriggerSettings { dockModel.menuBarTriggers }
    private let pointerAvailable = true

    private func binding<T>(_ keyPath: WritableKeyPath<MenuBarTriggerSettings, T>) -> Binding<T> {
        Binding(
            get: { dockModel.menuBarTriggers[keyPath: keyPath] },
            set: {
                var next = dockModel.menuBarTriggers
                next[keyPath: keyPath] = $0
                dockModel.setMenuBarTriggers(next)
            }
        )
    }

    /// Read-only conflict checks, like the other shortcuts.
    private func conflict(for chord: HotkeyChord?, sibling: (name: String, chord: HotkeyChord?)) -> String? {
        guard let chord else { return nil }
        let portside: [(name: String, chord: HotkeyChord?)] = [
            ("Open Settings", dockModel.settingsHotkey),
            ("dock hiding", .dockHiding),
            ("Command Center", dockModel.commandCenterHotkey),
            ("App Switcher", dockModel.switcherHotkey),
            sibling,
        ]
        return HotkeyConflicts.conflict(for: chord, system: HotkeyConflicts.systemHotkeys(), portside: portside)
    }

    private var warning: String? {
        conflict(for: settings.hotkey, sibling: ("Show Always Hidden", settings.alwaysHiddenHotkey)) ?? service.hotkeyFailure
    }

    private var alwaysHiddenWarning: String? {
        conflict(for: settings.alwaysHiddenHotkey, sibling: ("menu bar show and hide", settings.hotkey))
    }

    private func gesture(_ kind: MenuBarGestureGlyph.Kind, _ path: WritableKeyPath<MenuBarTriggerSettings, Bool>, title: String, detail: String) -> some View {
        Toggle(isOn: binding(path)) {
            HStack(spacing: 10) {
                MenuBarGestureGlyph(kind: kind)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(detail).helperStyle()
                }
            }
        }
    }

    var body: some View {
        if parts.contains(.presentation) { presentation }
        if parts.contains(.openWith) { openWith }
        if parts.contains(.hideAgain) { hideAgain }
    }

    private var presentation: some View {
        Section {
            SettingsChoiceCards(selection: Binding(get: { dockModel.menuBarPresentation }, set: { binding(\.presentation).wrappedValue = $0 }), choices: MenuBarPresentation.allCases.map { ($0, $0.title) }, columns: 3) {
                MenuBarPresentationPicture(presentation: $0)
            }
            .disabled(dockModel.notchShelfActive)
            if dockModel.notchShelfActive {
                Text("Top Notch is using the notch, so hidden items open in the Portside Bar. Turn Top Notch off to choose again.").helperStyle()
            }
            if dockModel.menuBarPresentation != .menuBar {
                SettingsChoiceCards(selection: binding(\.barLocation), choices: MenuBarBarLocation.allCases.map { ($0, $0.title) }, columns: 5) {
                    MenuBarLocationPicture(location: $0)
                }
            }
        } header: {
            Text("Show hidden items").settingsAnchor("Show hidden items")
        } footer: {
            Text("The Portside Bar is a panel under the menu bar. Hidden items open there.").footerStyle()
        }
    }

    private var openWith: some View {
        Section {
            gesture(.click, \.emptyClick, title: "Click anywhere on the menu bar", detail: "Any empty spot, including the notch. Double-click also shows Always Hidden.")
            gesture(.scroll, \.scroll, title: "Scroll on the menu bar", detail: "Scroll up shows, scroll down hides.")
            gesture(.hover, \.hover, title: "Hover over the menu bar", detail: "Shows your items after the pointer rests there.")
            HotkeyRecorderButton(
                title: "Shortcut",
                chord: settings.hotkey,
                defaultChord: nil,
                onChange: { chord in
                    var next = dockModel.menuBarTriggers
                    next.hotkey = chord
                    dockModel.setMenuBarTriggers(next)
                }
            )
            if let warning { Text(warning).helperStyle().foregroundStyle(.orange) }
            if service.isRunning, settings.hotkey != nil, service.secureInputOn {
                Text("Secure input is on right now (often a password field). The shortcut may not fire until it ends.").helperStyle()
            }
            HotkeyRecorderButton(
                title: "Show Always Hidden",
                chord: settings.alwaysHiddenHotkey,
                defaultChord: nil,
                onChange: { chord in
                    var next = dockModel.menuBarTriggers
                    next.alwaysHiddenHotkey = chord
                    dockModel.setMenuBarTriggers(next)
                }
            )
            if let alwaysHiddenWarning { Text(alwaysHiddenWarning).helperStyle().foregroundStyle(.orange) }
            if !service.isRunning { Text("Turn on Hide menu bar icons above to use these.").helperStyle() }
        } header: {
            Text("Open with").settingsAnchor("Open with")
        } footer: {
            Text("Clicks on menus and status icons still go to them.").footerStyle()
        }
    }

    private var hideAgain: some View {
        Section {
            SettingsChoiceCards(selection: binding(\.strategy), choices: MenuBarRehideStrategy.allCases.map { ($0, $0.title) }, columns: 3) {
                MenuBarRehidePicture(strategy: $0)
            }
            Picker("After", selection: binding(\.rehideSeconds)) {
                ForEach(MenuBarTriggerSettings.rehideChoices, id: \.self) { seconds in
                    Text(seconds == 0 ? "Never" : "\(seconds) seconds").tag(seconds)
                }
            }
            MenuBarRehideFlow(settings: settings)
            if let status = service.status { Text(status).helperStyle() }
        } header: {
            Text("Hide again").settingsAnchor("Hide again")
        } footer: {
            Text("Items stay while a menu is open, while the pointer is on the menu bar, and while this page is open.").footerStyle()
        }
    }
}

/// Whether Live Activities from a paired iPhone show.
private struct MenuBarLiveActivitiesSection: View {
    @ObservedObject var dockModel: DockModel
    let appList: MenuBarFileGrant?
    @StateObject private var model = MenuBarLiveActivities()

    private var keepsShowing: Bool { dockModel.menuBarTriggers.hidingMethod == .native }

    private func setKeepsShowing(_ on: Bool) {
        if on, let appList, !appList.isGranted { appList.request() }
        var next = dockModel.menuBarTriggers
        next.hidingMethod = on ? .native : .standard
        dockModel.setMenuBarTriggers(next)
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, value: Bool, set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { value }, set: set)) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 46, height: 26)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.07)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(detail).helperStyle()
                }
            }
        }
    }

    var body: some View {
        Section {
            if let iPhoneEnabled = model.iPhoneEnabled {
                row("iphone", "Live Activities from iPhone", "Sports scores, deliveries and other activity from your paired iPhone.", value: iPhoneEnabled) { model.setIPhone($0) }
            }
            if model.iPhoneEnabled == nil {
                Text("Not available on this version of macOS.").helperStyle()
            }
            if appList != nil {
            row(
                "eye", "Keep Live Activities showing",
                keepsShowing
                    ? "They stay while your items are hidden. With this on, Clock, Control Center, Siri and some apps can't be hidden."
                    : "Off, they disappear while your items are hidden.",
                value: keepsShowing
            ) { setKeepsShowing($0) }
            }
        } header: {
            Text("Live Activities").settingsAnchor("Live Activities")
        }
        .onAppear { model.refresh() }
    }
}

/// Settings most people never need to change.
private struct MenuBarAdvancedSection: View {
    @ObservedObject var dockModel: DockModel
    @ObservedObject var service: MenuBarTriggerService
    let files: (layout: MenuBarFileGrant, appList: MenuBarFileGrant)?

    private var settings: MenuBarTriggerSettings { dockModel.menuBarTriggers }

    private func binding<T>(_ keyPath: WritableKeyPath<MenuBarTriggerSettings, T>) -> Binding<T> {
        Binding(
            get: { dockModel.menuBarTriggers[keyPath: keyPath] },
            set: {
                var next = dockModel.menuBarTriggers
                next[keyPath: keyPath] = $0
                dockModel.setMenuBarTriggers(next)
            }
        )
    }

    var body: some View {
        Section {
            Picker(selection: binding(\.newItemsSection)) {
                ForEach(MenuBarSection.allCases) { Label($0.title, systemImage: $0.symbolName).tag($0) }
            } label: {
                Text("Put new icons in")
                Text("Where an app's icon goes the first time it appears.").helperStyle()
            }
            Picker(selection: binding(\.arrangement)) {
                ForEach(MenuBarArrangement.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Keep my order")
                Text("Automatic puts icons back in your order each time they show. Manual leaves them where they are.").helperStyle()
            }
            Picker(selection: binding(\.hidingMethod)) {
                ForEach(MenuBarHidingMethod.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("How icons are hidden")
                Text("Standard can hide any icon while Portside runs. Native uses macOS's own switch for each app, and keeps Live Activities showing.").helperStyle()
            }
            if let files {
                MenuBarGrantRow(title: "Put icons in order without moving the pointer", grant: files.layout)
                if settings.hidingMethod == .native { MenuBarGrantRow(title: "Native hiding needs the app list", grant: files.appList) }
            }
        } header: {
            Text("Advanced").settingsAnchor("Advanced")
        }
    }
}

private struct MenuBarIconPreview: View {
    let look: MenuBarLook

    var body: some View {
        if let image = look.controlArtwork(hidden: true, description: "Menu bar icon") {
            Image(nsImage: image)
                .renderingMode(image.isTemplate ? .template : .original)
                .foregroundStyle(.secondary)
        } else {
            Text("None").foregroundStyle(.secondary)
        }
    }
}

/// Pick the menu bar icon: suggestions that show whether your icons are
/// hidden, a search of every SF Symbol, or your own image.
private struct MenuBarIconPicker: View {
    @ObservedObject var dockModel: DockModel
    @State private var query = ""
    @State private var results: [String] = []
    @State private var hovered: String?
    @State private var failed = false

    private var look: MenuBarLook { dockModel.menuBarTriggers.look }

    private func change(_ edit: (inout MenuBarLook) -> Void) {
        var next = dockModel.menuBarTriggers
        edit(&next.look)
        dockModel.setMenuBarTriggers(next)
    }

    private func upload() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .svg, .pdf]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let stored = MenuBarControlImage.store(from: url, replacing: look.customImage) else {
            failed = true
            return
        }
        failed = false
        change {
            $0.controlIcon = .image
            $0.customImage = stored.name
            $0.customImageIsTemplate = stored.isTemplate
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsTextField("Search symbols", text: $query, kind: .search)
            ScrollView {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(MenuBarIconChoice.groups) { group in
                            Text(group.title).font(.caption).foregroundStyle(.secondary)
                            grid(group.choices.map(\.hidden))
                        }
                    }
                } else if results.isEmpty {
                    Text("No symbols match").foregroundStyle(.secondary).padding(.top, 24)
                } else {
                    grid(results)
                }
            }
            .frame(height: 260)
            if look.controlIcon == .image {
                Toggle("Match the menu bar's color", isOn: Binding(
                    get: { look.customImageIsTemplate },
                    set: { value in change { $0.customImageIsTemplate = value } }
                ))
            }
            if failed {
                Text("That file could not be used as an image.").helperStyle().foregroundStyle(.orange)
            }
            HStack {
                Button("Upload Image…", action: upload)
                Spacer()
                Button("No Icon") { change { $0.controlIcon = .off } }
            }
        }
        .padding(12)
        .frame(width: 320)
        .onChange(of: query) { _, text in results = MenuBarIconChoice.search(text, catalog: SymbolCatalog.shared.search(text)) }
    }

    private func grid(_ names: [String]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 8), spacing: 2) {
            ForEach(names, id: \.self) { tile($0) }
        }
    }

    /// Pointing at a tile shows how it looks while your icons are showing.
    private func tile(_ name: String) -> some View {
        let selected = look.pickedSymbol == name
        let choice = MenuBarIconChoice.choice(for: name)
        let title = choice?.title ?? name
        return Image(systemName: hovered == name ? choice?.shown ?? name : name)
            .font(.system(size: 16))
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.35) : Color.primary.opacity(hovered == name ? 0.1 : 0.0001))
            )
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hovered = name } else if hovered == name { hovered = nil }
            }
            .onTapGesture {
                change {
                    $0.controlIcon = .symbol
                    $0.customSymbol = name
                }
            }
            .help(title)
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The Portside Bar's and the real menu bar's look.
private struct MenuBarLookSection: View {
    @ObservedObject var dockModel: DockModel
    let supportsPortsideBar: Bool

    @AppStorage(PortsideMenuIcon.defaultsKey) private var showsAppIcon = true
    @State private var showIconPicker = false

    private var look: MenuBarLook { dockModel.menuBarTriggers.look }

    private func binding<Value>(_ path: WritableKeyPath<MenuBarLook, Value>) -> Binding<Value> {
        Binding(
            get: { dockModel.menuBarTriggers.look[keyPath: path] },
            set: { set(path, $0) }
        )
    }

    private func set<Value>(_ path: WritableKeyPath<MenuBarLook, Value>, _ value: Value, persist: Bool = true) {
        var next = dockModel.menuBarTriggers
        next.look[keyPath: path] = value
        dockModel.setMenuBarTriggers(next, persist: persist)
    }

    private func update(_ path: WritableKeyPath<MenuBarLook, DockBackground>) -> (Bool, (inout DockBackground) -> Void) -> Void {
        { persist, change in
            var next = dockModel.menuBarTriggers
            change(&next.look[keyPath: path])
            dockModel.setMenuBarTriggers(next, persist: persist)
        }
    }

    private func cornerSlider(_ path: WritableKeyPath<MenuBarLook, Double>) -> SettingsSlider {
        SettingsSlider(title: "Corner radius", value: look[keyPath: path], range: MenuBarLook.cornerRange, snap: 1, format: { "\(Int($0)) pt" }, set: { set(path, $0, persist: $1) })
    }

    var body: some View {
        Section {
            HStack(spacing: 10) {
                MenuBarIconPreview(look: look)
                    .frame(width: 34, height: 26)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                Text("Menu bar icon")
                Spacer()
                Button("Change…") { showIconPicker = true }
                    .popover(isPresented: $showIconPicker, arrowEdge: .trailing) { MenuBarIconPicker(dockModel: dockModel) }
            }
            Toggle(isOn: $showsAppIcon) {
                Text("Show the Portside menu")
                Text("The Portside logo in the menu bar. Without it, open Portside from Spotlight or Finder to reach Settings.").helperStyle()
            }
            if look.controlIcon == .off, !dockModel.menuBarTriggers.emptyClick, dockModel.menuBarTriggers.hotkey == nil {
                Text("Without the icon, turn on Click anywhere or set a shortcut, or nothing will open your items.").helperStyle().foregroundStyle(.orange)
            }
        } header: {
            Text("Icons").settingsAnchor("Icons")
        }
        if supportsPortsideBar {
            Section {
                SettingsChoiceCards(selection: binding(\.barStyle), choices: MenuBarBarStyle.allCases.map { ($0, $0.title) }, columns: 4) {
                    MenuBarBarStylePicture(style: $0, look: look, dock: dockModel.look)
                }
                if look.barStyle == .system || (look.barStyle == .menuBar && look.shape == .none) { cornerSlider(\.barCornerRadius) }
                if look.barStyle == .menuBar {
                    Text(look.shape == .none
                         ? "Uses the menu bar's background below. Pick a menu bar shape to give both one; until then the bar uses the system material."
                         : "Uses the menu bar's background and corners below, so changing them changes both.").helperStyle()
                }
                SettingsSlider(title: "Icon size", value: look.barIconSize, range: MenuBarLook.iconSizeRange, snap: 1, format: { "\(Int($0)) pt" }, set: { set(\.barIconSize, $0, persist: $1) })
            } header: {
                Text("Portside Bar style").settingsAnchor("Portside Bar style")
            }
            if look.barStyle == .custom {
                DockBackgroundEditor(background: look.barBackground, update: update(\.barBackground), surface: "bar", extra: { cornerSlider(\.barCornerRadius) }, header: { Text("Portside Bar background").settingsAnchor("Portside Bar background") })
            }
        }
        Section {
            SettingsChoiceCards(selection: binding(\.shape), choices: MenuBarShape.allCases.map { ($0, $0.title) }, columns: 4) {
                MenuBarShapePicture(shape: $0, look: look)
            }
        } header: {
            Text("Menu bar shape").settingsAnchor("Menu bar shape")
        } footer: {
            Text("Drawn behind your menu bar. macOS still picks the color of its text and icons.").footerStyle()
            if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                Text("Reduce Transparency is on, so macOS may cover this. Change it in System Settings > Accessibility > Display.").footerStyle()
            }
        }
        if look.shape != .none || (look.visualizer.playingShape ?? .none) != .none {
            DockBackgroundEditor(
                background: look.background,
                update: update(\.background),
                surface: "menu bar",
                extra: {
                    cornerSlider(\.cornerRadius)
                    Toggle("Shadow", isOn: binding(\.shadow))
                },
                header: { Text("Menu bar background").settingsAnchor("Menu bar background") }
            )
        }
    }
}

/// The menu bar shape's shape and look while music plays
/// (`look.visualizer.playingShape`, `playingLook`).
private struct MenuBarWhilePlayingSection: View {
    @ObservedObject var dockModel: DockModel

    private var look: MenuBarLook { dockModel.menuBarTriggers.look }

    private func set(_ change: (inout MenuBarLook) -> Void, persist: Bool = true) {
        var next = dockModel.menuBarTriggers
        change(&next.look)
        dockModel.setMenuBarTriggers(next, persist: persist)
    }

    /// The shape drawn while music plays, after the override.
    private var playingShape: MenuBarShape { look.visualizer.playingShape ?? look.shape }

    var body: some View {
        Section {
            Picker(selection: Binding(get: { look.visualizer.playingShape }, set: { value in set { $0.visualizer.playingShape = value } })) {
                Text("Don't change").tag(MenuBarShape?.none)
                ForEach(MenuBarShape.allCases) { Text($0.title).tag(MenuBarShape?.some($0)) }
            } label: {
                Text("Shape")
                Text("Switches to this shape while a song plays and back 1.5 s after it stops.").helperStyle()
            }
            Toggle(isOn: Binding(
                get: { look.visualizer.playingLook != nil },
                set: { on in set { $0.visualizer.playingLook = on ? MenuBarPlayingLook(from: $0) : nil } }
            )) {
                Text("Different look")
                Text(playingShape == .none
                     ? "Pick a shape above, or a menu bar shape, for the look to show on."
                     : "Its own background, border, corners and shadow while a song plays. Starts as a copy of the usual look.").helperStyle()
            }
        } header: {
            Text("While music plays").settingsAnchor("While music plays")
        }
        if let playing = look.visualizer.playingLook {
            DockBackgroundEditor(
                background: playing.background,
                update: { persist, change in
                    set({ look in
                        guard var next = look.visualizer.playingLook else { return }
                        change(&next.background)
                        look.visualizer.playingLook = next
                    }, persist: persist)
                },
                surface: "menu bar",
                extra: {
                    SettingsSlider(title: "Corner radius", value: playing.cornerRadius, range: MenuBarLook.cornerRange, snap: 1,
                                   format: { "\(Int($0)) pt" },
                                   set: { value, persist in set({ $0.visualizer.playingLook?.cornerRadius = value }, persist: persist) })
                    Toggle("Shadow", isOn: Binding(get: { playing.shadow }, set: { value in set { $0.visualizer.playingLook?.shadow = value } }))
                },
                header: { Text("Background while music plays").settingsAnchor("Background while music plays") }
            )
        }
    }
}

/// The music visualizer behind the menu bar (`look.visualizer`).
private struct MenuBarVisualizerSection: View {
    @ObservedObject var dockModel: DockModel

    private var settings: MenuBarVisualizerSettings { dockModel.menuBarTriggers.look.visualizer }

    private func set(_ change: (inout MenuBarVisualizerSettings) -> Void, persist: Bool = true) {
        var next = dockModel.menuBarTriggers
        change(&next.look.visualizer)
        dockModel.setMenuBarTriggers(next, persist: persist)
    }

    private func binding<Value>(_ path: WritableKeyPath<MenuBarVisualizerSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: path] }, set: { value in set { $0[keyPath: path] = value } })
    }

    var body: some View {
        Section {
            Picker("Style", selection: binding(\.style)) {
                ForEach(MenuBarVisualizerStyle.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if settings.style != .off {
                Picker("Color", selection: binding(\.color)) {
                    ForEach(MenuBarVisualizerColor.allCases) { Text($0.title).tag($0) }
                }
                Picker(selection: binding(\.area)) {
                    ForEach(MenuBarVisualizerArea.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text("Area")
                    Text(dockModel.menuBarTriggers.look.shape == .none
                         ? "No menu bar shape is drawn, so it fills the whole bar. Pick a shape above to match it."
                         : "Match menu bar shape keeps it inside the \(dockModel.menuBarTriggers.look.shape.title.lowercased()) shape.").helperStyle()
                }
                SettingsSlider(title: "Strength", value: settings.intensity, range: MenuBarVisualizerSettings.intensityRange, snap: 0.05,
                               format: { "\(Int(($0 * 100).rounded()))%" }, set: { value, persist in set({ $0.intensity = value }, persist: persist) })
                SettingsSlider(title: "Movement", value: settings.reactivity, range: MenuBarVisualizerSettings.reactivityRange, snap: 0.05,
                               format: { value in value < 0.6 ? "Calm" : value > 1.5 ? "Lively" : "\(Int((value * 100).rounded()))%" },
                               set: { value, persist in set({ $0.reactivity = value }, persist: persist) })
                Toggle(isOn: binding(\.followsSound)) {
                    Text("React to the sound")
                    Text(dockModel.restrictedMode
                         ? "Off in restricted mode; the animation keeps a steady pulse."
                         : "Listens only to the app that is playing. macOS asks once for System Audio Recording; nothing is recorded or saved. Off, it keeps a steady pulse.").helperStyle()
                }
            }
        } header: {
            Text("Music visualizer").settingsAnchor("Music visualizer")
        } footer: {
            Text("Moves behind the menu bar's icons while music plays. Album takes its color from the cover.").footerStyle()
        }
    }
}

private struct MenuBarGrantRow: View {
    let title: String
    @ObservedObject var grant: MenuBarFileGrant

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if grant.isGranted {
                Label("Allowed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else {
                Button("Grant Access") { grant.request() }
            }
        }
    }
}

/// Saved arrangements and named groups.
struct MenuBarProfilesSection: View {
    @ObservedObject var service: MenuBarLayoutService
    @State private var newProfile = ""
    @State private var newGroup = ""

    private func saveProfile() {
        guard !newProfile.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        service.saveNewProfile(named: newProfile)
        newProfile = ""
    }

    private func addGroup() {
        guard !newGroup.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        service.addGroup(named: newGroup)
        newGroup = ""
    }

    var body: some View {
        Section {
            ForEach(service.profiles) { profile in
                HStack {
                    Button(profile.name) { service.applyProfile(profile.id) }
                        .buttonStyle(.borderless)
                        .fontWeight(profile.id == service.activeProfileID ? .semibold : .regular)
                    Spacer()
                    Toggle("Use with these displays", isOn: Binding(
                        get: { profile.displayKey == MenuBarDisplaySet.current },
                        set: { service.setProfileMatchesDisplays(profile.id, matches: $0) }
                    ))
                    .toggleStyle(.checkbox)
                    Button { service.deleteProfile(profile.id) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete \(profile.name)")
                }
                HotkeyRecorderButton(title: "Shortcut", chord: profile.hotkey, defaultChord: nil, onChange: { service.setProfileHotkey(profile.id, chord: $0) })
            }
            HStack(spacing: 10) {
                Text("New profile")
                SettingsTextField("New profile name", text: $newProfile, onSubmit: saveProfile)
                Button("Save", action: saveProfile)
                    .disabled(newProfile.trimmingCharacters(in: .whitespaces).isEmpty)
                if service.activeProfileID != nil { Button("Update Current") { service.updateActiveProfile() } }
            }
        } header: {
            Text("Profiles").settingsAnchor("Profiles")
        } footer: {
            Text("A profile saves sections, order and groups. Switch from the menu bar icon's right-click menu or a shortcut.").footerStyle()
        }
        do {
            Section {
                ForEach(service.groups) { group in
                    HStack {
                        SettingsTextField("Group name", text: Binding(get: { group.name }, set: { service.renameGroup(group.id, to: $0) }))
                        Text("\(group.bundles.count) apps").helperStyle()
                        Toggle("Menu bar icon", isOn: Binding(get: { group.showsIcon }, set: { service.setGroupIcon(group.id, shown: $0) }))
                            .toggleStyle(.checkbox)
                        Button { service.removeGroup(group.id) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete \(group.name)")
                    }
                }
                HStack(spacing: 10) {
                    Text("New group")
                    SettingsTextField("New group name", text: $newGroup, onSubmit: addGroup)
                    Button("Add", action: addGroup)
                        .disabled(newGroup.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Groups").settingsAnchor("Groups")
            } footer: {
                Text("Right-click an icon in Visible, Hidden or Always Hidden to add its app to a group. Groups appear as rows in the Portside Bar.").footerStyle()
            }
        }

    }
}
