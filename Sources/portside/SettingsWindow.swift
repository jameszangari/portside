import Combine
import OSLog
import SwiftUI
import UniformTypeIdentifiers

/// Owns the Settings window. Unlike the dock panel this is a normal window.
/// While it is open Portside is a regular app (in the native Dock, Cmd+Tab
/// and its own dock); closing it hands focus back to the app that was
/// frontmost before and returns Portside to an accessory app.
///
/// While Settings is the key window on the current Space, DockEngine
/// temporarily suppresses auto-hide so the strip stays visible for live
/// preview. Losing key status (another app, miniaturize), switching to
/// another Space, or closing restores the saved auto-hide preference
/// without flipping the Settings toggle.
///
/// Every control writes straight to `DockModel`, which persists and
/// publishes, so the dock updates live (like a controlled input in React).
final class SettingsWindowController: NSObject, NSWindowDelegate {
    /// The activation policy changed (regular while open, accessory after).
    var onActivationPolicyChanged: (() -> Void)?
    /// Settings became or resigned the key window. Used to pin the dock
    /// visible while auto-hide is on and Settings is focused.
    var onKeyFocusChanged: ((Bool) -> Void)?
    /// A screen's visible frame minus the pinned dock (`DockReservation`).
    var usableFrame: ((NSScreen) -> NSRect)?

    private static let log = Logger(subsystem: "com.james.portside", category: "Settings")

    private let dockModel: DockModel
    private let layout: DockLayout
    private let trash: TrashController
    private let badges: DockBadges
    private let nativeDock: NativeDockController
    private let widgets: WidgetStore
    private let integrations: IntegrationSettings
    /// Read from the system each time the window opens.
    private let launchAtLogin = LaunchAtLogin()
    private var window: NSWindow?
    /// The other app that was frontmost most recently while Settings was
    /// open. Focus goes back to it on close; NSApp.deactivate() alone does
    /// not reliably do that.
    private var previousApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?
    private var reservationObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    /// Top-left corner `placeCentered` last set. While the window is still
    /// there, a reservation change re-centers it; once moved, it stays put.
    private var placedTopLeft: NSPoint?

    init(dockModel: DockModel, layout: DockLayout, nativeDock: NativeDockController, trash: TrashController, badges: DockBadges, widgets: WidgetStore, integrations: IntegrationSettings) {
        self.widgets = widgets
        self.integrations = integrations
        self.dockModel = dockModel
        self.layout = layout
        self.nativeDock = nativeDock
        self.trash = trash
        self.badges = badges
    }

    var isOpen: Bool { window?.isVisible == true || window?.isMiniaturized == true }

    /// The selected pane, kept across closing and reopening the window.
    private let navigation = SettingsNavigation()
    private var titleSync: AnyCancellable?

    /// Opens Settings on `tab` (Command Center's Settings rows).
    func show(tab: SettingsTab) {
        navigation.tab = tab
        show()
    }

    /// Opens Settings on one section, as a search result does.
    @MainActor func open(_ entry: SettingsSearchEntry) {
        show()
        navigation.open(entry)
    }

    /// Builds and lays out the window without showing it. That is most of what
    /// the first open waits for, so it is done once launch has settled.
    func prepare() {
        guard window == nil else { return }
        let started = ContinuousClock.now
        let window = makeWindow()
        self.window = window
        placeCentered(window)
        window.layoutIfNeeded()
        window.displayIfNeeded()
        Self.log.info("timing: prepared in \(started.duration(to: .now).description, privacy: .public)")
    }

    func show() {
        let started = ContinuousClock.now
        let isFirst = self.window == nil
        let window = self.window ?? makeWindow()
        self.window = window
        let built = ContinuousClock.now
        // Re-center whenever the window was closed or miniaturized so it
        // always opens in the same place (primary screen, dead center).
        // Cursor-screen centering drifted when Settings was opened from
        // different edges or displays.
        if !window.isVisible || window.isMiniaturized {
            if window.isMiniaturized { window.deminiaturize(nil) }
            placeCentered(window)
        }
        if reservationObserver == nil {
            // At launch Settings can open before the dock is measured.
            reservationObserver = NotificationCenter.default.addObserver(
                forName: .dockReservationDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self, let window = self.window, window.isVisible,
                      self.isAtPlacedPosition(window) else { return }
                self.placeCentered(window, size: window.frame.size)
            }
        }
        launchAtLogin.refreshInBackground()
        trash.refresh(reason: "Settings opened")
        if let front = NSWorkspace.shared.frontmostApplication, front != .current {
            previousApp = front
        }
        if spaceObserver == nil {
            // Settings left on another Space must not keep the dock pinned
            // (the edge would not reveal there); coming back pins it again.
            spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.reportFocus()
                // The window's Space flag can trail the notification by a turn.
                DispatchQueue.main.async { self?.reportFocus() }
            }
        }
        if activationObserver == nil {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app != .current else { return }
                self?.previousApp = app
            }
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            // The Dock tile is created by the policy change and starts with
            // the generic executable icon; an icon set while accessory does
            // not carry over.
            AppIcon.applyToDockTile()
            DispatchQueue.main.async { AppIcon.applyToDockTile() }
            onActivationPolicyChanged?()
        }
        // Plain activate() right after the policy change is dropped, which
        // leaves Portside last in Cmd+Tab until something else activates it.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // activate() is cooperative and the system can decline it. The
        // window must still come up on top, where one click makes it key.
        window.orderFrontRegardless()
        let ordered = ContinuousClock.now
        DispatchQueue.main.async {
            Self.log.info("timing: open (first: \(isFirst)) window built \(started.duration(to: built).description, privacy: .public), on screen \(started.duration(to: ordered).description, privacy: .public), responsive \(started.duration(to: .now).description, privacy: .public)")
        }
        // The toolbar attaches during the first layout and adds its height
        // below the placed frame; center again with the real size.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.isAtPlacedPosition(window) else { return }
            self.placeCentered(window, size: window.frame.size)
        }
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: SettingsView(
            dockModel: dockModel, layout: layout, nativeDock: nativeDock,
            launchAtLogin: launchAtLogin, trash: trash, badges: badges, widgets: widgets,
            integrations: integrations, navigation: navigation
        ))
        // The window sets the size (resizable within SettingsLayout's
        // bounds); panes scroll instead of growing it. The toolbar carries
        // the pane title.
        hosting.sizingOptions = []
        // Nothing bridged: the window owns its toolbar and title, so SwiftUI
        // adds no sidebar toggle and panes get the system scroll edge.
        hosting.sceneBridgingOptions = []
        let window = SettingsNSWindow(
            contentRect: NSRect(origin: .zero, size: SettingsLayout.windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        window.contentMinSize = SettingsLayout.minSize
        window.contentMaxSize = SettingsLayout.maxSize
        window.setContentSize(SettingsLayout.openSize)
        // The pane's name, like System Settings. Set here: the hosting
        // controller's title bridging does not reach this window.
        titleSync = navigation.$tab.sink { [weak window] in window?.title = $0.title }
        window.toolbar = NSToolbar(identifier: "PortsideSettings")
        window.toolbarStyle = .unifiedCompact
        window.isReleasedWhenClosed = false
        // Opening Settings from another Space brings it here instead of
        // switching back to the Space it was left on.
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.delegate = self
        // Do not restore a saved frame: position is always the primary
        // screen center (see placeCentered).
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame PortsideSettings")
        return window
    }

    /// Dead center of the primary display's visible area (menu bar and a
    /// pinned Portside excluded, like the native Dock). Uses the saved Settings size, not the live frame, so a
    /// stray resize cannot shift the next open. NSWindow.center() sits
    /// higher than center on purpose, so it is not used.
    private func placeCentered(_ window: NSWindow, size: NSSize? = nil) {
        guard let screen = NSScreen.screens.first else { return }
        let wanted = size ?? {
            window.setContentSize(SettingsLayout.openSize)
            return window.frame.size
        }()
        let area = usableFrame?(screen) ?? screen.visibleFrame
        // A size saved on a bigger display still fits this one.
        let size = NSSize(width: min(wanted.width, area.width), height: min(wanted.height, area.height))
        let frame = NSRect(
            x: (area.midX - size.width / 2).rounded(),
            y: (area.midY - size.height / 2).rounded(),
            width: size.width, height: size.height
        )
        window.setFrame(frame, display: false)
        placedTopLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
    }

    /// Still where `placeCentered` put it. Compares the top-left corner: the
    /// toolbar attaches after placement and grows the window downward.
    private func isAtPlacedPosition(_ window: NSWindow) -> Bool {
        placedTopLeft == NSPoint(x: window.frame.minX, y: window.frame.maxY)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Tile menus borrow key focus; if Settings grabs it back mid-open the
        // menu dismisses. Hold the menu's key panel and defer dock pinning.
        if MenuKeyFocus.shared.isPresenting {
            MenuKeyFocus.shared.reclaimKey()
            return
        }
        reportFocus()
    }

    func windowDidResignKey(_ notification: Notification) {
        if MenuKeyFocus.shared.isPresenting { return }
        reportFocus()
    }

    /// Focused means key and on the active Space. DockEngine ignores repeats.
    private func reportFocus(closing: Bool = false) {
        onKeyFocusChanged?(!closing && window?.isKeyWindow == true && window?.isOnActiveSpace == true)
    }

    /// Every resize stays within the bounds. `contentMinSize` alone did not
    /// hold (maintainer report: dragged narrower than the content, the
    /// sidebar was clipped out of view), so the delegate clamps too.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let content = sender.contentRect(forFrameRect: NSRect(origin: .zero, size: frameSize)).size
        let clamped = SettingsLayout.clamped(content)
        return sender.frameRect(forContentRect: NSRect(origin: .zero, size: clamped)).size
    }

    /// A resize the user made is kept for the next open, this run and later.
    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window else { return }
        SettingsLayout.savedSize = window.contentRect(forFrameRect: window.frame).size
    }

    func windowWillClose(_ notification: Notification) {
        reportFocus(closing: true)
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
        spaceObserver = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
        // Hand focus back first, while Portside is still a regular app that
        // owns activation. Dropping to accessory first lets macOS pick an
        // arbitrary app instead.
        if NSApp.isActive {
            if let previousApp, !previousApp.isTerminated {
                previousApp.activate(from: .current)
            } else {
                NSApp.deactivate()
            }
        }
        previousApp = nil
        DispatchQueue.main.async { [weak self] in
            guard self?.isOpen != true else { return }
            NSApp.setActivationPolicy(.accessory)
            self?.onActivationPolicyChanged?()
        }
    }
}

/// Cmd+W closes the window. Portside has no File menu to provide it.
private final class SettingsNSWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Shared sizes so every pane lines up.
enum SettingsLayout {
    /// Wide and short: a sidebar plus a scrolling pane.
    static let windowSize: NSSize = {
        #if DEBUG
        // Debug builds: taller window for full-pane screenshots.
        if let height = ProcessInfo.processInfo.environment["PORTSIDE_SETTINGS_HEIGHT"].flatMap(Double.init) {
            return NSSize(width: 900, height: height)
        }
        #endif
        return NSSize(width: 900, height: 620)
    }()
    /// Resizable between these (content size). The smallest keeps a pane's
    /// slider rows and Top Notch's preview whole; the largest stops panes
    /// from turning into long, empty lines.
    static let minSize = NSSize(width: 760, height: 460)
    static let maxSize = NSSize(width: 1240, height: 1100)

    /// The size Settings opens at: the user's last size, within the bounds,
    /// else `windowSize`. Saved in Portside's `UserDefaults` as
    /// `settingsWindowSize`.
    static var openSize: NSSize {
        guard let saved = savedSize else { return windowSize }
        return clamped(saved)
    }

    static func clamped(_ size: NSSize) -> NSSize {
        NSSize(width: min(maxSize.width, max(minSize.width, size.width)),
               height: min(maxSize.height, max(minSize.height, size.height)))
    }

    static var savedSize: NSSize? {
        get {
            #if DEBUG
            // Screenshot runs pin the size.
            if ProcessInfo.processInfo.environment["PORTSIDE_SETTINGS_HEIGHT"] != nil { return nil }
            #endif
            guard let text = UserDefaults.standard.string(forKey: savedSizeKey) else { return nil }
            let size = NSSizeFromString(text)
            return size.width > 0 && size.height > 0 ? size : nil
        }
        set { UserDefaults.standard.set(newValue.map { NSStringFromSize(clamped($0)) }, forKey: savedSizeKey) }
    }

    private static let savedSizeKey = "settingsWindowSize"

    static let sidebarWidth: CGFloat = 215
    /// Label column for slider rows.
    static let labelWidth: CGFloat = 136
    /// Value column for slider rows ("150 ms", "Instant").
    static let valueWidth: CGFloat = 56
}

/// Secondary helper text under a control.
extension Text {
    func helperStyle() -> some View {
        font(.system(size: 12)).foregroundStyle(.secondary)
    }

    /// Section footer: helper style, leading-aligned under the section
    /// (grouped Forms align footers trailing by default).
    func footerStyle() -> some View {
        helperStyle()
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Root

/// A Settings pane. The raw value is the stable ID Command Center and
/// `portside.openSettingsPane` use.
enum SettingsTab: String, CaseIterable, Identifiable {
    case dock, appearance, widgets, groups
    case commandCenter, switcher, menuBar, notch
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dock: "Dock"
        case .appearance: "Appearance"
        case .widgets: "Widgets"
        case .groups: "Groups"
        case .commandCenter: "Command Center"
        case .switcher: "App Switcher"
        case .menuBar: "Menu Bar"
        case .notch: "Top Notch"
        case .general: "General"
        }
    }

    var symbol: String {
        switch self {
        case .dock: "dock.rectangle"
        case .appearance: "paintbrush"
        case .widgets: "square.grid.2x2"
        case .groups: "folder"
        case .commandCenter: "magnifyingglass"
        case .switcher: "rectangle.on.rectangle"
        case .menuBar: "menubar.rectangle"
        case .notch: "macbook.gen2"
        case .general: "gearshape"
        }
    }

    /// Sidebar sections, top to bottom.
    static let sidebarGroups: [(title: String, tabs: [SettingsTab])] = [
        ("Desktop", [.dock, .appearance, .widgets, .groups]),
        ("Tools", [.commandCenter, .switcher, .menuBar, .notch]),
        ("Portside", [.general]),
    ]
}

/// The selected Settings pane, owned by the window controller so a command
/// can pick the pane before or while the window is open.
final class SettingsNavigation: ObservableObject {
    @Published var tab: SettingsTab = SettingsNavigation.initialTab
    /// Bumped by each search result, so picking the same one again still scrolls.
    @Published private(set) var scrollRequest = 0
    @Published private(set) var scrollTarget: String?
    @Published private(set) var highlight: String?
    private var clearHighlight: Task<Void, Never>?

    /// Opens a search result: the pane, then its section, briefly highlighted.
    @MainActor
    func open(_ entry: SettingsSearchEntry) {
        tab = entry.tab
        scrollTarget = entry.section
        highlight = entry.section
        scrollRequest += 1
        clearHighlight?.cancel()
        clearHighlight = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            self?.highlight = nil
        }
    }

    /// Debug builds: `PORTSIDE_SETTINGS_TAB=widgets` opens that pane, for
    /// screenshots of a sandboxed run.
    private static var initialTab: SettingsTab {
        #if DEBUG
        if let name = ProcessInfo.processInfo.environment["PORTSIDE_SETTINGS_TAB"], let tab = SettingsTab(rawValue: name) {
            return tab
        }
        #endif
        return .dock
    }
}

/// System Settings-style layout: a fixed sidebar of panes on the left, the
/// selected pane's form on the right. React analogy: a layout route with a
/// nav column and an outlet.
struct SettingsView: View {
    // Plain references: the root only hands these to the panes, which
    // observe what they show. Observing them here rebuilt the sidebar and
    // the open pane on every badge count or dock size change.
    let dockModel: DockModel
    let layout: DockLayout
    let nativeDock: NativeDockController
    let launchAtLogin: LaunchAtLogin
    let trash: TrashController
    let badges: DockBadges
    let widgets: WidgetStore
    let integrations: IntegrationSettings

    @ObservedObject var navigation: SettingsNavigation

    private var tab: SettingsTab { navigation.tab }

    var body: some View {
        NavigationSplitView {
            SettingsSidebar(selection: $navigation.tab, onOpen: { navigation.open($0) })
                .navigationSplitViewColumnWidth(min: SettingsLayout.sidebarWidth, ideal: SettingsLayout.sidebarWidth, max: SettingsLayout.sidebarWidth)
        } detail: {
            ScrollViewReader { proxy in
                Group {
                    switch tab {
                    case .dock: DockSettings(dockModel: dockModel, trash: trash)
                    case .appearance: AppearanceSettings(dockModel: dockModel, layout: layout, badges: badges)
                    case .widgets: WidgetSettings(dockModel: dockModel, widgets: widgets)
                    case .groups: GroupSettings(dockModel: dockModel)
                    case .commandCenter: CommandCenterSettings(dockModel: dockModel, integrations: integrations)
                    case .switcher: AppSwitcherSettings(dockModel: dockModel, integrations: integrations)
                    case .menuBar: MenuBarSettings(dockModel: dockModel, integrations: integrations)
                    case .notch: AgentNotchSettingsView(model: dockModel) {
                        navigation.open(SettingsSearchEntry(.commandCenter, "Clipboard History", "Clipboard History", ""))
                    }
                    case .general: GeneralSettings(dockModel: dockModel, layout: layout, nativeDock: nativeDock, launchAtLogin: launchAtLogin, integrations: integrations)
                    }
                }
                .formStyle(.grouped)
                .environment(\.settingsHighlight, navigation.highlight)
                .environment(\.openPortsideStyle) { navigation.open(SettingsSearchEntry(.appearance, "Portside style", "Portside style", "")) }
                .onChange(of: navigation.scrollRequest) {
                    guard let target = navigation.scrollTarget else { return }
                    // A pane just switched to needs a moment to lay out.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(180))
                        withAnimation { proxy.scrollTo(target, anchor: .top) }
                    }
                }
            }
        }
        .frame(minWidth: SettingsLayout.minSize.width, maxWidth: .infinity, minHeight: SettingsLayout.minSize.height, maxHeight: .infinity)
    }
}

// MARK: - Sidebar

/// App identity at the top, the panes, and the update check at the bottom.
private struct SettingsSidebar: View {
    @Binding var selection: SettingsTab
    let onOpen: (SettingsSearchEntry) -> Void
    /// Redraws the identity icon when the app icon changes.
    @ObservedObject private var icons = IconCache.shared
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var status: String?
    @State private var checking = false
    @State private var clearStatus: Task<Void, Never>?
    /// Set when a check finds a newer release; presents the update sheet.
    @State private var offer: UpdateOffer?
    /// Where the rows' icons start, from the sidebar's edge. The list's own
    /// insets differ between macOS versions and cannot be set, so the header
    /// and footer read them to share one left edge.
    @State private var rowLeading: CGFloat = 16
    @State private var sidebarLeading: CGFloat = 0
    @State private var firstRowLeading: CGFloat?

    private var results: [SettingsSearchEntry] { SettingsSearch.results(query) }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search settings", text: $query, prompt: Text(SettingsTextField.Kind.search.hint))
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { if let first = results.first { onOpen(first) } }
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.08)))
        .padding(.horizontal, rowLeading)
        .padding(.bottom, 6)
        .background(Button("") { searchFocused = true }.keyboardShortcut("f").hidden())
    }

    @ViewBuilder private var searchResults: some View {
        if results.isEmpty {
            Text("No matching settings").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(results) { entry in
                Button { onOpen(entry) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: entry.tab.symbol).foregroundStyle(.secondary).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.title).lineLimit(1)
                            Text(entry.path).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(entry.title), \(entry.path)")
            }
            .listStyle(.sidebar)
        }
    }

    var body: some View {
        sidebarContent
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    identity
                    searchField
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { updates }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { sidebarLeading = $0 }
            .onChange(of: firstRowLeading) { updateRowLeading() }
            .onChange(of: sidebarLeading) { updateRowLeading() }
    }

    @ViewBuilder private var sidebarContent: some View {
        if isSearching {
            searchResults
        } else {
            paneList
        }
    }

    private var paneList: some View {
        List(selection: Binding(get: { selection }, set: { if let tab = $0 { selection = tab } })) {
            ForEach(SettingsTab.sidebarGroups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.tabs) { tab in
                        Label(tab.title, systemImage: tab.symbol)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { x in
                                if tab == SettingsTab.allCases.first { firstRowLeading = x }
                            }
                            .tag(tab)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func updateRowLeading() {
        guard let firstRowLeading else { return }
        rowLeading = max(0, firstRowLeading - sidebarLeading)
    }

    private var identity: some View {
        HStack(spacing: 10) {
            Image(nsImage: AppIcon.image(points: 36))
                .resizable()
                .interpolation(.high)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(AppInfo.name).font(.headline)
                HStack(spacing: 5) {
                    Text("v\(AppInfo.version)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if AppInfo.dev != nil {
                        Text("DEV")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.orange, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                            .accessibilityLabel("Development build")
                    }
                }
                // Which local build is running, so a test is never on a stale one.
                if let dev = AppInfo.dev {
                    Text(dev.summary())
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        // Author and build details don't fit the sidebar; hover shows them.
        .help(AppInfo.versionLine)
        .padding(.horizontal, rowLeading)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private var updates: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Message sits above the button; the button stays pinned to the corner.
            if let status {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            Button(checking ? "Checking…" : "Check for Updates", action: checkForUpdates)
                .controlSize(.small)
                .disabled(checking)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The button's bezel fills its frame, while the icons above it have
        // about this much empty margin.
        .padding(.horizontal, rowLeading + 3)
        .padding(.top, 8)
        .padding(.bottom, rowLeading + 3)
        .sheet(item: $offer) { offer in
            UpdateSheet(offer: offer, onClose: { self.offer = nil })
        }
    }

    private func checkForUpdates() {
        clearStatus?.cancel()
        clearStatus = Task { @MainActor in
            checking = true
            let result = await UpdateChecker.check()
            checking = false
            switch result {
            case .available(let version, let page, let dmgURL):
                withAnimation { status = nil }
                offer = UpdateOffer(version: version, releaseURL: page, dmgURL: dmgURL)
                return
            default:
                withAnimation { status = result.message }
            }
            await clearStatusLater()
        }
    }

    private func clearStatusLater() async {
        try? await Task.sleep(for: .seconds(6))
        guard !Task.isCancelled else { return }
        withAnimation { status = nil }
    }
}

/// A newer release found by a check.
struct UpdateOffer: Identifiable {
    let version: String
    let releaseURL: URL
    let dmgURL: URL?
    var id: String { version }
}

/// Offers a newer release, then downloads and installs it from inside the
/// sheet. The browser opens only from the Open Release Page button.
struct UpdateSheet: View {
    let offer: UpdateOffer
    let onClose: () -> Void

    private enum Phase {
        case ready
        case working(UpdateStep)
        case failed(String)
    }

    @State private var phase = Phase.ready

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: AppIcon.image(points: 64))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.title3.weight(.semibold))
                        Text("You have version \(AppInfo.version).")
                            .foregroundStyle(.secondary)
                    }
                    detail
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            buttons
        }
        .padding(24)
        .frame(width: 460)
    }

    private var title: String {
        switch phase {
        case .ready: "Portside \(offer.version) is available"
        case .working: "Updating to Portside \(offer.version)"
        case .failed: "Couldn't install Portside \(offer.version)"
        }
    }

    /// Why this copy can't install the update itself, if so.
    private var blocker: String? {
        if !UpdateChecker.canInstallInPlace {
            return "This copy isn't running from an installed Portside.app, so it can't replace itself."
        }
        if offer.dmgURL == nil {
            return "This release has no disk image to install."
        }
        return nil
    }

    @ViewBuilder
    private var detail: some View {
        switch phase {
        case .ready:
            Text(blocker ?? "Portside will download it, quit, replace itself, and reopen. Your settings are kept.")
                .fixedSize(horizontal: false, vertical: true)
        case .working(let step):
            progress(step)
        case .failed(let reason):
            Text(reason)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    /// A bar that fills while the size is known and sweeps otherwise.
    private func progress(_ step: UpdateStep) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch step {
            case .downloading(let received, let total) where total > 0:
                ProgressView(value: Double(received), total: Double(total))
                    .progressViewStyle(.linear)
            default:
                ProgressView().progressViewStyle(.linear)
            }
            HStack {
                Text(stepTitle(step))
                Spacer()
                if case .downloading(let received, let total) = step, total > 0 {
                    Text("\(byteCount(received)) of \(byteCount(total))")
                        .monospacedDigit()
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func stepTitle(_ step: UpdateStep) -> String {
        switch step {
        case .downloading: "Downloading…"
        case .installing: "Installing…"
        case .restarting: "Restarting…"
        }
    }

    private func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    @ViewBuilder
    private var buttons: some View {
        switch phase {
        case .ready:
            HStack {
                Spacer()
                if blocker == nil {
                    Button("Later", action: onClose).keyboardShortcut(.cancelAction)
                    Button("Download and Install", action: install).keyboardShortcut(.defaultAction)
                } else {
                    Button("Close", action: onClose).keyboardShortcut(.cancelAction)
                    Button("Open Release Page", action: openReleasePage).keyboardShortcut(.defaultAction)
                }
            }
        case .working:
            // Nothing to cancel: the app quits as soon as the new one is staged.
            EmptyView()
        case .failed:
            HStack {
                Button("Open Release Page", action: openReleasePage)
                Spacer()
                Button("Close", action: onClose).keyboardShortcut(.cancelAction)
                Button("Try Again", action: install).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func openReleasePage() {
        NSWorkspace.shared.open(offer.releaseURL)
        onClose()
    }

    private func install() {
        guard let dmgURL = offer.dmgURL else { return }
        phase = .working(.downloading(received: 0, total: -1))
        Task { @MainActor in
            do {
                try await UpdateChecker.downloadAndInstall(dmgURL: dmgURL, version: offer.version) { step in
                    phase = .working(step)
                }
                onClose()
                await UpdateChecker.quitForSwap()
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}

// MARK: - Dock

/// Where the dock sits and how it behaves. Controls that only matter in some
/// states (the hide delays) appear only then, instead of sitting greyed out.
private struct DockSettings: View {
    @ObservedObject private var accessibility = AccessibilityTrust.shared
    @ObservedObject var dockModel: DockModel
    @ObservedObject var trash: TrashController
    @ObservedObject private var activity = AppActivity.shared

    var body: some View {
        Form {
            Section {
                Picker("Position", selection: Binding(
                    get: { dockModel.edge },
                    set: { dockModel.setEdge($0) }
                )) {
                    ForEach(DockEdge.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .settingsAnchor("Layout")

                DockPlacementPreviewCard(
                    edge: dockModel.edge,
                    autoHide: dockModel.autoHide,
                    reserveSpace: dockModel.reserveSpace,
                    showTrash: dockModel.showTrash
                )

                Toggle(isOn: Binding(
                    get: { dockModel.autoHide },
                    set: { dockModel.setAutoHide($0) }
                )) {
                    Text("Hide dock automatically")
                    Text(dockModel.autoHide
                         ? "Slides away until the pointer touches the screen edge. Paused while Settings is open."
                         : "Off, the dock is always in view.")
                        .helperStyle()
                }
                .settingsAnchor("Auto-hide")

                if !dockModel.autoHide {
                    Toggle(isOn: Binding(
                        get: { dockModel.reserveSpace },
                        set: { on in
                            dockModel.setReserveSpace(on)
                            if on {
                                accessibility.requestAccess(forFeature: "keeping windows clear of the dock")
                            }
                        }
                    )) {
                        Text("Keep windows clear of the dock")
                        Text("Maximized windows stop at the dock, like the macOS Dock.").helperStyle()
                    }
                    if dockModel.reserveSpace && !accessibility.isTrusted {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Needs Accessibility access to resize other apps' windows. After an update, use Grant Access to reset a stale permission, then reopen Portside.").helperStyle()
                            HStack {
                                Button("Grant Access…") {
                                    accessibility.requestAccess(forFeature: "keeping windows clear of the dock")
                                }
                                Button("Open Accessibility Settings") { accessibility.openSettings() }
                            }
                        }
                    }
                }

                Toggle("Show Trash", isOn: Binding(
                    get: { dockModel.showTrash },
                    set: { dockModel.setShowTrash($0) }
                ))
                if let notice = trash.notice {
                    Text(notice).helperStyle()
                }
                if trash.accessDenied && !dockModel.trashAccessHintDismissed {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Full Disk Access (or Finder Automation) lets the Trash show when it is full.").helperStyle()
                        HStack {
                            Button("Open Full Disk Access") {
                                dockModel.dismissTrashAccessHint()
                                TrashController.openFullDiskAccessSettings()
                            }
                            Button("Dismiss") { dockModel.dismissTrashAccessHint() }
                        }
                    }
                }
            }

            Section {
                SettingsFold("Speed", symbol: "timer", summary: timingSummary) {
                    if dockModel.autoHide {
                        SettingsSlider(
                            title: "Wait before showing",
                            value: dockModel.revealDelay,
                            range: DockModel.revealDelayRange,
                            snap: 0.01,
                            format: settingsSeconds,
                            set: { dockModel.setRevealDelay($0, persist: $1) }
                        )
                        SettingsSlider(
                            title: "Wait before hiding",
                            value: dockModel.hideDelay,
                            range: DockModel.hideDelayRange,
                            snap: 0.01,
                            format: settingsSeconds,
                            set: { dockModel.setHideDelay($0, persist: $1) }
                        )
                    }
                    SettingsSlider(
                        title: "Slide time",
                        value: dockModel.animationDuration,
                        range: DockModel.animationDurationRange,
                        snap: 0.01,
                        format: settingsSeconds,
                        set: { dockModel.setAnimationDuration($0, persist: $1) }
                    )
                    Toggle("Bounce icons while apps open", isOn: Binding(
                        get: { dockModel.animateOpeningApplications },
                        set: { dockModel.setAnimateOpeningApplications($0) }
                    ))
                    Button("Reset Speed") { dockModel.resetTimingToDefaults() }
                }

                SettingsFold("Apps", symbol: "app.dashed", summary: appsSummary) {
                    Toggle(isOn: Binding(
                        get: { dockModel.showIndicators },
                        set: { dockModel.setShowIndicators($0) }
                    )) {
                        Text("Mark open apps")
                        Text("A small dot next to each app that is running.").helperStyle()
                    }
                    Toggle(isOn: Binding(
                        get: { dockModel.showRecents },
                        set: { dockModel.setShowRecents($0) }
                    )) {
                        Text("Show recent apps")
                        Text("The last \(DockModel.recentAppsLimit) apps you quit, after the running ones.").helperStyle()
                    }
                    Toggle(isOn: Binding(
                        get: { dockModel.dimHiddenApps },
                        set: { dockModel.setDimHiddenApps($0) }
                    )) {
                        Text("Fade hidden apps")
                        Text("Apps you hide with ⌘H get a see-through icon.").helperStyle()
                    }
                }

                SettingsFold("Activity Icons", symbol: "record.circle", summary: activitySummary) {
                    Text("Small icons on an app's tile that show what it is doing.").helperStyle()
                    activityToggle(\.camera, .camera, "Camera", "The app is using a camera.")
                    activityToggle(\.microphone, .microphone, "Microphone", "The app is using the microphone.")
                    activityToggle(\.audio, .audio, "Sound", "The app is playing sound.")
                    if dockModel.activityIcons.audio {
                        activityToggle(\.measureAudioPlayback, nil, "Only while you can hear it", "Some apps say they are playing when they are silent. This listens for real sound and needs System Audio Recording. Nothing is recorded. Music production apps always work this way.")
                        if let notice = activity.audioMeasurementNotice {
                            Text(notice).helperStyle()
                        }
                        if dockModel.activityIcons.measureAudioPlayback || activity.audioMeasurementNotice != nil {
                            Button("Open System Audio Recording Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                    }
                    activityToggle(\.working, .working, "Working", "The app is busy. To choose which apps, right-click one in the dock, then Options.")
                }
            }
        }
    }

    private var timingSummary: String {
        guard dockModel.autoHide else { return "Animations" }
        func after(_ seconds: Double) -> String { seconds < 0.005 ? "at once" : "after \(settingsSeconds(seconds))" }
        return "Shows \(after(dockModel.revealDelay)), hides \(after(dockModel.hideDelay))"
    }

    private var appsSummary: String {
        settingsList([("Open app dots", dockModel.showIndicators), ("Recent apps", dockModel.showRecents),
                      ("Faded hidden apps", dockModel.dimHiddenApps)], none: "All off")
    }

    private var activitySummary: String {
        let icons = dockModel.activityIcons
        return settingsList([("Camera", icons.camera), ("Microphone", icons.microphone), ("Sound", icons.audio), ("Working", icons.working)])
    }

    private func activityToggle(_ key: WritableKeyPath<ActivityIconSettings, Bool>, _ chip: ActivityKind?, _ title: String, _ help: String) -> some View {
        Toggle(isOn: Binding(
            get: { dockModel.activityIcons[keyPath: key] },
            set: {
                var next = dockModel.activityIcons
                next[keyPath: key] = $0
                dockModel.setActivityIcons(next)
            }
        )) {
            HStack(spacing: 10) {
                // The icon itself, as it looks on a tile.
                Group { if let chip { ActivityChip(kind: chip, iconSize: 60) } }
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(help).helperStyle()
                }
            }
        }
    }
}

// MARK: - Updates

/// Updates section: flags other installed Portside copies that Open at Login
/// or Spotlight might launch instead of this one.
private struct UpdatesAuthSection: View {
    @State private var status: String?
    @Binding var otherCopies: [InstalledCopy]

    /// Hidden while there is nothing to show, so no header sits alone.
    var body: some View {
        if !otherCopies.isEmpty || status != nil {
            Section {
                ForEach(otherCopies) { copy in
                    otherCopyRow(copy)
                }
                if let status {
                    Text(status).helperStyle()
                }
            } header: {
                Text("Updates").settingsAnchor("Updates")
            }
        }
    }

    /// Only shown when running from an installed .app; under `swift run`
    /// every built copy would be "other".
    static func currentCopies() -> [InstalledCopy] {
        UpdateChecker.canInstallInPlace ? UpdateChecker.otherInstalledCopies() : []
    }

    private func otherCopyRow(_ copy: InstalledCopy) -> some View {
        let path = (copy.url.path as NSString).abbreviatingWithTildeInPath
        let older = UpdateChecker.isNewer(AppInfo.version, than: copy.version)
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Another copy: v\(copy.version)")
                Text("\(path)\(older ? ". Older than this one; Open at Login or Spotlight may launch it instead." : "")")
                    .helperStyle()
            }
            Spacer()
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([copy.url])
            }
            Button("Move to Trash") {
                NSWorkspace.shared.recycle([copy.url]) { _, error in
                    DispatchQueue.main.async {
                        status = error.map { "Couldn't move it to the Trash: \($0.localizedDescription)" }
                            ?? "Moved \(path) to the Trash."
                        otherCopies = Self.currentCopies()
                    }
                }
            }
        }
    }
}

// MARK: - General

/// Portside's own icon: four thumbnails, the chosen one ringed in the accent.
private struct AppIconPicker: View {
    let choice: AppIconChoice
    let set: (AppIconChoice) -> Void
    /// Read so the System thumbnail redraws when light or dark mode changes.
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("App icon")
            HStack(spacing: 14) {
                ForEach(AppIconChoice.allCases) { option in
                    Button { set(option) } label: {
                        VStack(spacing: 4) {
                            Image(nsImage: AppIcon.image(for: option, points: 48))
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 48, height: 48)
                                .padding(3)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .strokeBorder(Color.accentColor, lineWidth: option == choice ? 2.5 : 0)
                                }
                            Text(option.title)
                                .font(.caption)
                                .foregroundStyle(option == choice ? .primary : .secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(option.title) app icon")
                    .accessibilityAddTraits(option == choice ? [.isButton, .isSelected] : .isButton)
                }
            }
            Text((choice == .system ? "Light in light mode, Dark in dark mode. " : "")
                 + "Finder keeps the original icon.")
                .helperStyle()
        }
    }
}

/// App-level settings: startup, the Settings shortcut, hiding the macOS
/// Dock, and importing from it.
private struct GeneralSettings: View {
    @ObservedObject var dockModel: DockModel
    @ObservedObject var layout: DockLayout
    let nativeDock: NativeDockController
    @ObservedObject var launchAtLogin: LaunchAtLogin
    @ObservedObject var integrations: IntegrationSettings

    @State private var importRequest: ImportRequest?
    @State private var canUndoImport = DockModel.hasBeforeImport
    @State private var importStatus: String?
    @State private var otherCopies: [InstalledCopy] = []
    @State private var diagnosticsCopied = false
    @State private var debugExporting = false
    @State private var debugExportStatus: String?

    /// Asks where to save, then builds the zip off the main thread and
    /// shows it in Finder.
    private func exportDebugReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = DebugDump.defaultName()
        guard panel.runModal() == .OK, let zip = panel.url else { return }
        debugExporting = true
        debugExportStatus = "Collecting, this can take a minute…"
        let files = DebugDump.mainThreadFiles(report: Diagnostics.text(model: dockModel, integrations: integrations))
        Task { @MainActor in
            let error = await Task.detached { () -> String? in
                do { try DebugDump.write(files, to: zip); return nil } catch { return error.localizedDescription }
            }.value
            debugExporting = false
            debugExportStatus = error ?? "Saved"
            if error == nil { NSWorkspace.shared.activateFileViewerSelecting([zip]) }
        }
    }

    /// Import clamps the native icon size to what fits, like the slider.
    private var maxIconSize: CGFloat {
        max(layout.fitTileSize, DockModel.iconSizeRange.lowerBound + 1)
    }

    var body: some View {
        Form {
            Section {
                LaunchAtLoginRow(launchAtLogin: launchAtLogin)
                    .settingsAnchor("Startup")
                Toggle(isOn: Binding(
                    get: { dockModel.openSettingsOnLaunch },
                    set: { dockModel.setOpenSettingsOnLaunch($0) }
                )) {
                    Text("Open Settings when Portside launches")
                }
                .settingsAnchor("Settings at launch")
                AppIconPicker(choice: dockModel.appIcon) { dockModel.setAppIcon($0) }
                    .settingsAnchor("App icon")
                Toggle(isOn: Binding(
                    get: { dockModel.hideNativeDock },
                    // Async: hiding may open a modal alert, which should not
                    // run inside SwiftUI's binding update. The toggle shows
                    // the model, so it only turns on after a verified hide.
                    set: { hidden in DispatchQueue.main.async { nativeDock.setHidden(hidden) } }
                )) {
                    Text("Hide the macOS Dock")
                    Text("So you only see Portside's. It comes back when you turn this off or quit. Mission Control still shows it.").helperStyle()
                }
                .settingsAnchor("macOS Dock")
                if dockModel.hideNativeDock {
                    Text("Tip: ⌥⌘D also shows and hides the macOS Dock. If that gets in the way, turn it off in System Settings > Keyboard > Keyboard Shortcuts > Launchpad & Dock.").helperStyle()
                }
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { dockModel.automaticUpdateChecks },
                    set: { dockModel.setAutomaticUpdateChecks($0) }
                ))
                .settingsAnchor("Automatic updates")
                HotkeyRecorderButton(
                    title: "Shortcut to open Settings",
                    chord: dockModel.settingsHotkey,
                    defaultChord: .settingsDefault,
                    onChange: { dockModel.setSettingsHotkey($0) }
                )
                .settingsAnchor("Keyboard")
            }

            Section {
                SettingsFold("Permissions", symbol: "lock.shield", summary: permissionsSummary) {
                    PermissionsRows(integrations: integrations)
                }
                SettingsFold("Import", symbol: "square.and.arrow.down", summary: "Bring apps over from the macOS Dock") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Button("Import from macOS Dock...") {
                                importStatus = nil
                                importRequest = ImportRequest(NativeDockImport.readSnapshot())
                            }
                            if canUndoImport {
                                Button("Undo last import") { undoImport() }
                            }
                        }
                        Text(importStatus ?? "Apps, position and icon size. Nothing in the macOS Dock changes.")
                            .helperStyle()
                    }
                }
                SettingsFold("Restricted mode", symbol: "building.2", summary: integrations.restricted ? "On" : "Off. For Macs managed by work or school") {
                    WorkMacRows(integrations: integrations)
                }
                SettingsFold("Troubleshooting", symbol: "stethoscope", summary: "Reports to send when something is wrong", anchors: ["Diagnostics", "Debug Report"]) {
                    HStack {
                        Button("Copy Diagnostics") {
                            Diagnostics.copy(model: dockModel, integrations: integrations)
                            diagnosticsCopied = true
                        }
                        if diagnosticsCopied { Text("Copied").helperStyle() }
                    }
                    .settingsAnchor("Diagnostics")
                    Text("Copies versions, settings and permissions to paste into a bug report. No app names, files or personal data.").helperStyle()
                    HStack {
                        Button("Export Debug Report…") { exportDebugReport() }
                            .disabled(debugExporting)
                        if let debugExportStatus { Text(debugExportStatus).helperStyle() }
                    }
                    .settingsAnchor("Debug Report")
                    Text("Saves a zip with more detail, including Portside's logs. It has app names and menu bar titles in it, so look it over before you send it.").helperStyle()
                }
            }

            OtherModulesSection(integrations: integrations)

            UpdatesAuthSection(otherCopies: $otherCopies)
        }
        .sheet(item: $importRequest) { request in
            ImportSheet(
                snapshot: request.snapshot,
                hasExistingFile: true,
                onCancel: { importRequest = nil },
                onImport: { mode, look in
                    importRequest = nil
                    runImport(request.snapshot, replace: mode == .replace, applyLook: look)
                }
            )
        }
        .onAppear {
            canUndoImport = DockModel.hasBeforeImport
            otherCopies = UpdatesAuthSection.currentCopies()
        }
        .keepsIntegrationsCurrent(integrations)
    }

    private var permissionsSummary: String {
        let missing = integrations.missingPermissions.count
        return missing == 0 ? "All allowed" : "\(integrations.permissions.count - missing) of \(integrations.permissions.count) allowed"
    }

    private func runImport(_ snapshot: NativeDockSnapshot, replace: Bool, applyLook: Bool) {
        do {
            let r = try dockModel.importFromNativeDock(snapshot, replace: replace, applyLook: applyLook, fitTileSize: maxIconSize)
            var parts = ["Added \(r.added) \(r.added == 1 ? "app" : "apps")"]
            if replace { parts.append("removed \(r.removed)") }
            if r.inGroups > 0 { parts.append("\(r.inGroups) already in groups") }
            if snapshot.missingApps > 0 { parts.append("skipped \(snapshot.missingApps) missing") }
            if !snapshot.folderStacks.isEmpty {
                parts.append("\(snapshot.folderStacks.count) folder \(snapshot.folderStacks.count == 1 ? "stack" : "stacks")")
            }
            if snapshot.othersSkipped > 0 {
                parts.append("skipped \(snapshot.othersSkipped) file or missing \(snapshot.othersSkipped == 1 ? "tile" : "tiles")")
            }
            if r.appliedLook { parts.append("set position and size") }
            importStatus = parts.joined(separator: ", ") + "."
        } catch {
            importLogger.error("import failed: \(error.localizedDescription, privacy: .public)")
            importStatus = "Import failed: \(error.localizedDescription)"
        }
        canUndoImport = DockModel.hasBeforeImport
    }

    private func undoImport() {
        do {
            try dockModel.undoLastImport()
            importStatus = "Restored your dock from before the last import."
        } catch {
            importLogger.error("undo failed: \(error.localizedDescription, privacy: .public)")
            importStatus = "Undo failed: \(error.localizedDescription)"
        }
        canUndoImport = DockModel.hasBeforeImport
    }
}


private struct ImportRequest: Identifiable, Equatable {
    let id = UUID()
    let snapshot: NativeDockSnapshot
    init(_ snapshot: NativeDockSnapshot) { self.snapshot = snapshot }
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// "Open Portside at login". Shows the system's status, never a stored
/// value: a failed toggle snaps back to whatever macOS reports.
private struct LaunchAtLoginRow: View {
    @ObservedObject var launchAtLogin: LaunchAtLogin

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(
                get: { launchAtLogin.isOn },
                set: { launchAtLogin.setEnabled($0) }
            )) {
                Text("Open Portside at login")
                if let helper {
                    Text(helper).helperStyle()
                }
                if let error = launchAtLogin.error {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
            }
            .disabled(!launchAtLogin.isAvailable)

            if launchAtLogin.isAvailable && launchAtLogin.status == .requiresApproval {
                Button("Open Login Items Settings...") { launchAtLogin.openLoginItemsSettings() }
                    .font(.system(size: 12))
            }
        }
    }

    private var helper: String? {
        guard launchAtLogin.isAvailable else { return "Available when running Portside.app." }
        switch launchAtLogin.status {
        case .requiresApproval:
            return "Allow Portside in System Settings > General > Login Items."
        case .notFound:
            // Also what macOS 27 reports before the first registration.
            return "Not registered with macOS yet. Turning this on adds Portside to Login Items."
        default:
            return nil
        }
    }
}

/// Continuous Form slider: label in the Form column (aligned with toggles and
/// pickers), no tick marks, value right-aligned. Snaps in the binding.
/// Updates live while dragging and saves once when the drag ends; keyboard
/// and accessibility changes have no drag, so they save at once.
struct SettingsSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    /// Values round to a multiple of this (0.01 s = 10 ms, 1 pt).
    let snap: Double
    let format: (Double) -> String
    var labelWidth = SettingsLayout.labelWidth
    var valueWidth = SettingsLayout.valueWidth
    /// (new value, persist)
    let set: (Double, Bool) -> Void

    /// The thumb's value while dragging. The slider shows this rather than
    /// `value`, so it always follows the cursor, and the release commits it
    /// (not a `value` captured before the drag, which snapped back).
    @State private var draft: Double?

    var body: some View {
        let shown = draft ?? value
        LabeledContent {
            HStack(spacing: 12) {
                Slider(
                    value: Binding(
                        get: { draft ?? value },
                        set: { raw in
                            let next = snapped(raw)
                            if draft != nil { draft = next }
                            set(next, draft == nil)
                        }
                    ),
                    in: range,
                    onEditingChanged: { editing in
                        if editing {
                            draft = value
                        } else if let final = draft {
                            draft = nil
                            set(final, true)
                        }
                    }
                )
                .controlSize(.regular)
                .labelsHidden()
                .accessibilityLabel(title)
                .accessibilityValue(format(shown))
                // SwiftUI can leave NSSlider tick marks on for some ranges;
                // clear them so the track stays a single clean line.
                .background(SliderTickClear())
                Text(format(shown))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: valueWidth, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        } label: {
            // Fixed width so every Settings section shares one label column,
            // matching toggles/pickers instead of growing with the longest title.
            Text(title)
                .frame(width: labelWidth, alignment: .leading)
        }
    }

    private func snapped(_ raw: Double) -> Double {
        min(max((raw / snap).rounded() * snap, range.lowerBound), range.upperBound)
    }
}

/// Finds the nearest hosting `NSSlider` and removes tick marks.
private struct SliderTickClear: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.setFrameSize(NSSize(width: 1, height: 1))
        DispatchQueue.main.async { Self.clear(from: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { Self.clear(from: nsView) }
    }

    private static func clear(from view: NSView) {
        func findSlider(in root: NSView) -> NSSlider? {
            if let slider = root as? NSSlider { return slider }
            for child in root.subviews {
                if let slider = findSlider(in: child) { return slider }
            }
            return nil
        }
        var node: NSView? = view
        while let current = node {
            if let slider = findSlider(in: current) {
                if slider.numberOfTickMarks != 0 {
                    slider.numberOfTickMarks = 0
                    slider.allowsTickMarkValuesOnly = false
                    slider.needsDisplay = true
                }
                return
            }
            node = current.superview
        }
    }
}

// MARK: - Appearance

private struct AppearanceSettings: View {
    @ObservedObject var dockModel: DockModel
    @ObservedObject var layout: DockLayout
    @ObservedObject var badges: DockBadges
    /// Same limit the separator drag clamps to. Kept one point above the
    /// minimum so the slider range is never empty.
    private var maxIconSize: CGFloat {
        max(layout.fitTileSize, DockModel.iconSizeRange.lowerBound + 1)
    }

    @State private var backgroundOpen = false

    var body: some View {
        Form {
            Section {
                DockLookPreview(dockModel: dockModel, iconSize: min(dockModel.iconSize, maxIconSize))
                SettingsSlider(
                    title: "Icon size",
                    value: min(Double(dockModel.iconSize), Double(maxIconSize)),
                    range: Double(DockModel.iconSizeRange.lowerBound)...Double(maxIconSize),
                    snap: 1,
                    format: { "\(Int($0)) pt" },
                    set: { dockModel.setIconSize(min(CGFloat($0), maxIconSize), persist: $1) }
                )
                .settingsAnchor("Size")
                if maxIconSize < DockModel.iconSizeRange.upperBound, dockModel.iconSize >= maxIconSize {
                    Text("This is the biggest size that fits. Remove some items from the dock for bigger icons.").helperStyle()
                }
                SettingsSlider(
                    title: "Space between icons",
                    value: Double(dockModel.iconGap),
                    range: Double(DockModel.iconGapRange.lowerBound)...Double(DockModel.iconGapRange.upperBound),
                    snap: 1,
                    format: { "\(Int($0)) pt" },
                    set: { dockModel.setIconGap(CGFloat($0), persist: $1) }
                )

                Toggle(isOn: Binding(
                    get: { dockModel.magnificationEnabled },
                    set: { dockModel.setMagnificationEnabled($0) }
                )) {
                    Text("Magnification")
                    Text("Icons grow under the pointer. Hold Control-Shift to switch it for a moment.").helperStyle()
                }
                if dockModel.magnificationEnabled {
                    SettingsSlider(
                        title: "Size under the pointer",
                        value: Double(dockModel.magnifiedSize),
                        range: Double(DockModel.magnifiedSizeRange.lowerBound)...Double(DockModel.magnifiedSizeRange.upperBound),
                        snap: 1,
                        format: { "\(Int($0)) pt" },
                        set: { dockModel.setMagnifiedSize(CGFloat($0), persist: $1) }
                    )
                }
            }

            Section {
                SettingsChoiceCards(
                    selection: Binding(get: { dockModel.iconStyle }, set: { dockModel.setIconStyle($0) }),
                    choices: IconStyle.allCases.map { ($0, $0.title) }, columns: 2
                ) { IconStylePicture(style: $0) }
            } header: {
                Text("Icon style").settingsAnchor("Icon style")
            } footer: {
                Text("Match macOS follows the icon style in System Settings > Appearance. Original uses each app's own artwork.").footerStyle()
            }

            Section {
                SettingsFold("Badges", symbol: "app.badge", summary: badgesSummary) {
                    Toggle(isOn: Binding(
                        get: { dockModel.showBadges },
                        set: { dockModel.setShowBadges($0) }
                    )) {
                        Text("Show notification badges")
                        Text(badges.isAvailable ? "The red counts on apps with something new." : "Not available on this version of macOS.").helperStyle()
                    }
                    .disabled(!badges.isAvailable)

                    if badges.isAvailable && dockModel.showBadges {
                        HStack(spacing: 12) {
                            Picker("Badge color", selection: Binding(
                                get: { dockModel.badgeColor },
                                set: { dockModel.setBadgeColor($0) }
                            )) {
                                ForEach(BadgeColor.allCases) { choice in
                                    if choice == .custom { Divider() }
                                    Text(choice.title).tag(choice)
                                }
                            }
                            DockBadgeLabel(text: "3", iconSize: 48, style: dockModel.badgeStyle)
                            DockBadgeLabel(text: "128", iconSize: 48, style: dockModel.badgeStyle)
                        }
                    }
                    if dockModel.badgeColor == .custom {
                        // Badges are always opaque, so no Opacity slider.
                        PaletteColorEditor(color: dockModel.badgeCustomColor, showsOpacity: false) { value, persist in
                            dockModel.setBadgeCustomColor(value, persist: persist)
                        }
                    }
                }
                SettingsFoldRow("Portside style", symbol: "paintbrush", summary: backgroundSummary, open: $backgroundOpen)
            }

            if backgroundOpen {
                Section {
                    PortsideStylePreview(look: dockModel.look)
                    Text("One look for everything Portside draws: the dock, its labels and menus, groups, the menu bar shape, the Portside Bar, Command Center and the App Switcher. The Top Notch stays black to match your Mac's notch.").helperStyle()
                }
                DockBackgroundEditor(
                    background: dockModel.background,
                    update: { persist, change in dockModel.updateBackground(persist: persist, change) },
                    extra: {
                        SettingsSlider(
                            title: "Corner radius",
                            value: Double(dockModel.cornerRadius),
                            range: Double(DockModel.cornerRadiusRange.lowerBound)...Double(DockModel.cornerRadiusRange.upperBound),
                            snap: 1,
                            format: { "\(Int($0)) pt" },
                            set: { dockModel.setCornerRadius(CGFloat($0), persist: $1) }
                        )
                        HStack {
                            Button("Reset \(dockModel.background.style.title)") { dockModel.resetBackgroundStyleToDefaults() }
                                .help("Resets this style and the corner radius. Other styles keep their settings.")
                            Button("Reset Appearance") { dockModel.resetAppearanceToDefaults() }
                                .help("Resets icon style, background and corner radius. Sizes and badges are not changed.")
                        }
                    },
                    header: { Text("Background") }
                )
            }
        }
    }

    private var badgesSummary: String {
        guard badges.isAvailable else { return "Not available" }
        return dockModel.showBadges ? "On, \(dockModel.badgeColor.title)" : "Off"
    }

    private var backgroundSummary: String {
        let background = dockModel.background
        let detail = background.style == .glass ? background.glass.variant.title : background.solid.fill.title
        return "\(background.style.title), \(detail)"
    }
}

/// The Dock's background controls, for anything drawn with a `DockBackground`.
struct DockBackgroundEditor<Extra: View, Header: View>: View {
    let background: DockBackground
    /// (persist, change)
    let update: (Bool, (inout DockBackground) -> Void) -> Void
    /// Named in the help text.
    var surface = "dock"
    @ViewBuilder let extra: () -> Extra
    @ViewBuilder let header: () -> Header

    @State private var editingEndColor = false
    @State private var openPanel: Panel?

    private enum Panel { case fill, adjustments, rimColor, solidBorderColor }

    var body: some View {
        Section {
            Picker("Background", selection: binding(\.style)) {
                ForEach(DockBackgroundStyle.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)

            switch background.style {
            case .glass: glassControls
            case .solid: solidControls
            }

            extra()
        } header: {
            header()
        } footer: {
            Text(backgroundHelp).footerStyle()
        }

        if background.style == .glass && background.glass.variant == .custom {
            customGlassSections
        }
    }

    private var backgroundHelp: String {
        switch background.style {
        case .glass: background.glass.variant == .regular
            ? "The macOS Dock's glass."
            : "Starts from the macOS Dock's glass. Reset returns to it."
        case .solid: "A color or gradient. Blur softens what sits behind the \(surface)."
        }
    }

    // MARK: Background controls

    private func binding<T>(_ path: WritableKeyPath<DockBackground, T>) -> Binding<T> {
        Binding(
            get: { background[keyPath: path] },
            set: { value in update(true) { $0[keyPath: path] = value } }
        )
    }

    private func percentSlider(_ title: String, _ path: WritableKeyPath<DockBackground, Double>) -> SettingsSlider {
        SettingsSlider(
            title: title,
            value: background[keyPath: path],
            range: 0...1,
            snap: 0.01,
            format: { "\(Int(($0 * 100).rounded()))%" },
            set: { value, persist in update(persist) { $0[keyPath: path] = value } }
        )
    }

    private func colorEditor(_ path: WritableKeyPath<DockBackground, PaletteColor>, showsOpacity: Bool,
                             opacityTitle: String = "Opacity") -> PaletteColorEditor {
        PaletteColorEditor(color: background[keyPath: path], showsOpacity: showsOpacity,
                           opacityTitle: opacityTitle) { value, persist in
            update(persist) { $0[keyPath: path] = value }
        }
    }

    @ViewBuilder private var glassControls: some View {
        Picker("Glass", selection: binding(\.glass.variant)) {
            ForEach(GlassVariant.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder private var customGlassSections: some View {
        let glass = background.glass
        Section(header: Text("Glass").settingsAnchor("Glass")) {
            Toggle("Follow macOS blur", isOn: binding(\.glass.followsSystemBlur))
            if !glass.followsSystemBlur {
                glassSlider("Blur", \.glass.blurRadius, GlassBackground.blurRange, snap: 0.5) { String(format: "%.1f pt", $0) }
            }
            Toggle("Refraction", isOn: binding(\.glass.lens))
            panelRow("Fill", .fill) { ColorChip(color: glass.fill.color, size: 18) }
            if openPanel == .fill {
                colorEditor(\.glass.fill, showsOpacity: true)
            }
            panelRow("Color adjustments", .adjustments) { EmptyView() }
            if openPanel == .adjustments {
                glassSlider("Saturation", \.glass.saturation, GlassBackground.saturationRange, snap: 0.05, format: percent)
                glassSlider("Brightness", \.glass.brightness, GlassBackground.brightnessRange, snap: 0.01) { String(format: "%+.0f%%", $0 * 100) }
                glassSlider("Contrast", \.glass.contrast, GlassBackground.contrastRange, snap: 0.05, format: percent)
            }
        }
        Section {
            percentSlider("Opacity", \.glass.rimOpacity)
            if glass.rimOpacity > 0 {
                glassSlider("Width", \.glass.rimWidth, GlassBackground.rimWidthRange, snap: 0.5) { String(format: "%.1f pt", $0) }
                panelRow("Color", .rimColor) { ColorChip(color: glass.rimColor.opaqueColor, size: 18) }
                if openPanel == .rimColor {
                    colorEditor(\.glass.rimColor, showsOpacity: false)
                }
            }
        } header: {
            Text("Border").settingsAnchor("Border")
        } footer: {
            Text("The glass's own edge. 35% matches the macOS Dock; 0% removes it.").footerStyle()
        }
    }

    /// A row that expands what sits under it, closing any other open row.
    private func panelRow<Trailing: View>(_ title: String, _ panel: Panel, @ViewBuilder trailing: () -> Trailing) -> some View {
        Button {
            openPanel = openPanel == panel ? nil : panel
        } label: {
            HStack(spacing: 10) {
                Text(title)
                Spacer()
                trailing()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(openPanel == panel ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func borderControls(_ path: WritableKeyPath<DockBackground, DockBorder>) -> some View {
        let border = background[keyPath: path]
        HStack(spacing: 12) {
            Text("Border")
            Spacer()
            Toggle("Border", isOn: binding(path.appending(path: \.isOn)))
                .toggleStyle(.switch)
                .labelsHidden()
        }
        if border.isOn {
            glassSlider("Border width", path.appending(path: \.width), DockBorder.widthRange, snap: 0.5) { String(format: "%.1f pt", $0) }
            panelRow("Border color", .solidBorderColor) { ColorChip(color: border.color.color, size: 18) }
            if openPanel == .solidBorderColor {
                colorEditor(path.appending(path: \.color), showsOpacity: true)
            }
        }
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    private func glassSlider(_ title: String, _ path: WritableKeyPath<DockBackground, Double>, _ range: ClosedRange<Double>,
                             snap: Double, format: @escaping (Double) -> String) -> SettingsSlider {
        SettingsSlider(
            title: title,
            value: background[keyPath: path],
            range: range,
            snap: snap,
            format: format,
            set: { value, persist in update(persist) { $0[keyPath: path] = value } }
        )
    }

    @ViewBuilder private var solidControls: some View {
        let solid = background.solid
        let editingEnd = solid.fill.isGradient && editingEndColor
        Picker("Fill", selection: binding(\.solid.fill)) {
            ForEach(SolidFill.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        if solid.fill.isGradient {
            // Two stops: click a chip to edit it.
            HStack(spacing: 10) {
                Text("Colors")
                Spacer()
                ColorChip(color: solid.color.color, isSelected: !editingEnd) { editingEndColor = false }
                    .help(solid.fill == .radial ? "Center color" : "Start color")
                Button {
                    update(true) { bg in
                        swap(&bg.solid.color, &bg.solid.endColor)
                    }
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .buttonStyle(.borderless)
                .help("Swap colors")
                ColorChip(color: solid.endColor.color, isSelected: editingEnd) { editingEndColor = true }
                    .help(solid.fill == .radial ? "Edge color" : "End color")
            }
        } else {
            HStack(spacing: 10) {
                Text("Color")
                Spacer()
                ColorChip(color: solid.color.color)
            }
        }
        // Per-color opacity only matters for gradient stops (a fade); a
        // single color uses the Opacity slider below. Still shown if a
        // single color was left translucent, so it can be undone.
        let stop = editingEnd ? solid.endColor : solid.color
        colorEditor(editingEnd ? \.solid.endColor : \.solid.color,
                    showsOpacity: solid.fill.isGradient || stop.opacity < 1,
                    opacityTitle: solid.fill.isGradient ? "Stop Opacity" : "Color Opacity")
        if solid.fill == .linear {
            SettingsSlider(
                title: "Angle",
                value: solid.angle,
                range: SolidBackground.angleRange,
                snap: 1,
                format: { "\(Int($0))°" },
                set: { value, persist in update(persist) { $0.solid.angle = value } }
            )
        }
        percentSlider("Opacity", \.solid.opacity)
        Toggle("Blur", isOn: binding(\.solid.blur))
        if solid.blur {
            Picker("Blur material", selection: binding(\.solid.blurMaterial)) {
                ForEach(FrostMaterial.allCases) { Text($0.title).tag($0) }
            }
        }
        borderControls(\.solid.border)
    }
}

// MARK: - Widgets

private struct WidgetSettings: View {
    @ObservedObject var dockModel: DockModel
    /// Live widgets, for the row previews.
    @ObservedObject var widgets: WidgetStore

    var body: some View {
        Form {
            // Fixed catalog order, grouped: turning a widget off or on never
            // moves its row. Dock order is set by dragging in the dock.
            ForEach(Array(WidgetCatalog.groups.enumerated()), id: \.offset) { index, group in
                Section {
                    ForEach(group.kinds, id: \.self) { kind in
                        WidgetRow(kind: kind, dockModel: dockModel, host: widgets.hosts.first { $0.id == kind })
                    }
                } header: {
                    Text(group.title)
                } footer: {
                    if index == WidgetCatalog.groups.count - 1 {
                        Text("Drag widgets in the dock to reorder them. On a left or right dock, every widget is small.").footerStyle()
                    }
                }
            }

            if dockModel.widgetKinds.contains(AgentStatusWidget.kind) || dockModel.showAgentNotch {
                AgentHooksSection()
            }

            if dockModel.widgetKinds.contains(UsageWidget.kind) || dockModel.showAgentNotch {
                Section {
                    SettingsFold("AI plans to show", symbol: "gauge.with.dots.needle.33percent", summary: usageSummary) {
                        ForEach(AgentProvider.all) { provider in
                            Toggle(isOn: Binding(
                                get: { UsageConsent.isShown(provider.id, in: dockModel) },
                                set: { UsageConsent.setShown(provider.id, $0, in: dockModel) }
                            )) {
                                Text("\(provider.name) by \(provider.vendor)")
                                Text(provider.usageDetail).helperStyle()
                            }
                            .toggleStyle(.switch)
                        }
                        Toggle(isOn: Binding(
                            get: { dockModel.usageCopilotCLIEnabled },
                            set: { dockModel.setUsageCopilotCLIEnabled($0) }
                        )) {
                            Text("Ask the Copilot command line tool")
                            Text("Off, Portside uses your GitHub CLI sign-in for Copilot instead. Some work Macs block the Copilot tool.").helperStyle()
                        }
                    }
                }
            }
        }
    }

    private var usageSummary: String {
        settingsList(AgentProvider.all.map { ($0.name, UsageConsent.isShown($0.id, in: dockModel)) }, none: "None")
    }
}

/// One widget: a live preview (the tile itself, at the chosen size) or a
/// dimmed sample of it when off, the name and what it shows, the size choice
/// while on, and the switch.
/// Every row is the same height.
private struct WidgetRow: View {
    let kind: String
    @ObservedObject var dockModel: DockModel
    let host: WidgetHost?

    /// Preview tile size: three units fit in `previewWidth`.
    static let previewTile: CGFloat = 26
    static let previewGap: CGFloat = 3
    static var previewWidth: CGFloat { previewTile * 3 + previewGap * 2 }

    var body: some View {
        if let info = WidgetCatalog.info(kind) {
            let enabled = host != nil
            let natural = WidgetCatalog.naturalSize(kind)
            let sizes = WidgetSize.choices(upTo: natural)
            let size = dockModel.widgetSize(for: kind, natural: natural, edge: .bottom)
            HStack(spacing: 12) {
                Group {
                    if let host {
                        host.previewView
                            .environment(\.widgetSize, size)
                    } else {
                        WidgetSamples.tile(kind)
                            .environment(\.widgetSize, size)
                            .saturation(0.3)
                            .opacity(0.75)
                    }
                }
                .environment(\.dockTileSize, Self.previewTile)
                .environment(\.dockIconGap, Self.previewGap)
                .allowsHitTesting(false)
                .frame(width: Self.previewWidth, alignment: .leading)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(info.name)
                    Text(WidgetSamples.about(kind)).helperStyle().lineLimit(1)
                }
                Spacer()
                if enabled, sizes.count > 1 {
                    WidgetSizePicker(sizes: sizes, selection: size) { size in
                        withAnimation(.easeOut(duration: 0.15)) { dockModel.setWidgetSize(kind, size) }
                    }
                }
                Toggle(info.name, isOn: Binding(
                    get: { enabled },
                    set: { on in
                        dockModel.setWidget(kind, enabled: on)
                        if on, kind == UsageWidget.kind {
                            for id in dockModel.usageProviders where !dockModel.usageAllowed(id) {
                                if UsageConsent.request(id) { dockModel.setUsageConsent(id, granted: true) }
                            }
                        }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }
            .frame(height: 38)
        }
    }
}

/// Install / remove the hooks the Agents widget reads. Status is re-read
/// when the section appears and after each action.
private struct AgentHooksSection: View {
    @State private var statuses: [String: AgentHooks.Status] = [:]
    @State private var error: String?

    private var found: [AgentHooks.Target] {
        AgentHooks.targets.filter { statuses[$0.id] != .notFound }
    }

    private var installed: Bool {
        !found.isEmpty && found.allSatisfy { statuses[$0.id] == .installed }
    }

    var body: some View {
        Section(header: Text("Connect your agents").settingsAnchor("Connect your agents")) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(found.isEmpty ? "No agents found" : "\(names): \(installed ? "connected" : "not connected")")
                    Text(detail).helperStyle()
                }
                Spacer()
                if installed {
                    Button("Disconnect") { run(AgentHooks.uninstall) }
                } else {
                    Button("Connect") { run(AgentHooks.install) }
                        .disabled(found.isEmpty)
                }
            }
            if let error {
                Text(error).helperStyle().foregroundStyle(.red)
            }
        }
        .onAppear(perform: reload)
    }

    private var detail: String {
        if found.isEmpty {
            return "Install Claude Code or Codex first, then connect them here."
        }
        return installed
            ? "Portside knows when they are working or done. Restart sessions that were already open."
            : "Lets Portside see when they are working or done. Adds a small hook to their settings, which are backed up first."
    }

    private var names: String { found.map(\.name).joined(separator: " and ") }

    private func reload() {
        statuses = Dictionary(uniqueKeysWithValues: AgentHooks.targets.map { ($0.id, AgentHooks.status($0)) })
    }

    private func run(_ action: () throws -> Void) {
        do {
            try action()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        reload()
    }
}

// MARK: - Groups

private struct GroupSettings: View {
    @ObservedObject var dockModel: DockModel

    var body: some View {
        Form {
            Section(header: Text("Groups").settingsAnchor("Groups")) {
                if dockModel.groups.isEmpty {
                    GroupPreviewCard(opensOnHover: dockModel.openGroupsOnHover)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("You have no groups yet")
                        Text("To make one, right-click an app in the dock and choose Add to Group.").helperStyle()
                    }
                } else {
                    ForEach(dockModel.groups) { group in
                        GroupSettingsRow(group: group, dockModel: dockModel)
                    }
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { dockModel.openGroupsOnHover },
                    set: { dockModel.setOpenGroupsOnHover($0) }
                )) {
                    Text("Open groups when you point at them")
                    Text("Off, a group opens when you click it.").helperStyle()
                }
                .settingsAnchor("Opening")
                if dockModel.openGroupsOnHover {
                    SettingsSlider(
                        title: "Wait before opening",
                        value: dockModel.groupHoverDelay,
                        range: DockModel.groupHoverDelayRange,
                        snap: 0.01,
                        format: settingsSeconds,
                        set: { dockModel.setGroupHoverDelay($0, persist: $1) }
                    )
                    SettingsSlider(
                        title: "Wait before closing",
                        value: dockModel.groupHoverCloseGrace,
                        range: DockModel.groupHoverCloseGraceRange,
                        snap: 0.01,
                        format: settingsSeconds,
                        set: { dockModel.setGroupHoverCloseGrace($0, persist: $1) }
                    )
                }
            }
        }
    }
}

private struct GroupSettingsRow: View {
    let group: FolderGroup
    @ObservedObject var dockModel: DockModel

    @State private var draft = ""
    @State private var confirmingDelete = false
    @State private var choosingIcon = false
    @State private var hovering = false
    @State private var iconHovering = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Button { choosingIcon = true } label: {
                GroupMiniIcon(group: group)
                    // Hover (or the open picker) shows a pencil, so the
                    // icon reads as editable.
                    .overlay {
                        let shown = iconHovering || choosingIcon
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.black.opacity(shown ? 0.45 : 0))
                            .overlay(
                                Image(systemName: "pencil")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .opacity(shown ? 1 : 0)
                            )
                            .animation(.easeOut(duration: 0.12), value: shown)
                    }
            }
                .buttonStyle(.plain)
                .onHover { iconHovering = $0 }
                .help("Change the group's dock icon")
                .accessibilityLabel("Change icon")
                .popover(isPresented: $choosingIcon, arrowEdge: .bottom) {
                    GroupIconPicker(icon: group.icon) { dockModel.setGroupIcon(groupID: group.id, to: $0, persist: $1) }
                        .padding(12)
                }

            VStack(alignment: .leading, spacing: 0) {
                nameField
                Text(group.apps.count == 1 ? "1 app" : "\(group.apps.count) apps")
                    .helperStyle()
            }

            Spacer(minLength: 8)

            Button("Change Icon…") { choosingIcon = true }
                .help("Pick a symbol and color for the group's dock tile")
            Button("Ungroup") { dockModel.ungroup(groupID: group.id) }
                .help("Put the apps back in the dock")
            Button("Delete…") { confirmingDelete = true }
                .help("Remove the group and its apps from the dock")
        }
        .padding(.vertical, 2)
        .onAppear { draft = group.name }
        .onChange(of: group.name) { _, name in draft = name }
        .onChange(of: nameFocused) { _, focused in if !focused { commit() } }
        .confirmationDialog(
            "Delete \"\(group.name)\" and remove its \(group.apps.count) apps from the dock?",
            isPresented: $confirmingDelete
        ) {
            Button("Delete", role: .destructive) { dockModel.removeGroup(groupID: group.id) }
        }
    }

    /// Always boxed, so it reads as editable; the box strengthens on hover or
    /// focus.
    private var nameField: some View {
        let active = hovering || nameFocused
        return TextField("Group name", text: $draft, prompt: Text(SettingsTextField.Kind.name.hint))
            .labelsHidden()
            .textFieldStyle(.plain)
            .focused($nameFocused)
            .onSubmit(commit)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor).opacity(nameFocused ? 1 : 0.5))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(active ? Color(nsColor: .separatorColor) : Color.primary.opacity(0.18))
            )
            .padding(.horizontal, -6)
            .frame(maxWidth: 220, alignment: .leading)
            .onHover { hovering = $0 }
            .accessibilityLabel("Group name")
    }

    /// Blank names revert to the current name.
    private func commit() {
        dockModel.renameGroup(groupID: group.id, to: draft)
        draft = dockModel.groups.first { $0.id == group.id }?.name ?? group.name
    }
}

/// Small 2x2 preview of a group's first four apps, like its dock tile.
private struct GroupMiniIcon: View {
    let group: FolderGroup
    @ObservedObject private var icons = IconCache.shared

    private let size: CGFloat = 36

    var body: some View {
        let cell: CGFloat = 14
        let grid = Array(repeating: GridItem(.fixed(cell), spacing: 2), count: 2)
        if let icon = group.icon {
            GroupIconArtwork(icon: icon, size: size)
        } else {
            appGrid(cell: cell, grid: grid)
        }
    }

    private func appGrid(cell: CGFloat, grid: [GridItem]) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(.quaternary)
            .overlay {
                LazyVGrid(columns: grid, spacing: 2) {
                    ForEach(group.apps.prefix(4)) { app in
                        Image(nsImage: icons.icon(for: app.url))
                            .resizable()
                            .interpolation(.high)
                            .frame(width: cell, height: cell)
                    }
                }
                .frame(width: cell * 2 + 2, height: cell * 2 + 2, alignment: .topLeading)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
