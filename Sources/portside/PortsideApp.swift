import Carbon.HIToolbox
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Process entry point. Runs before SwiftUI and AppKit start, so native
/// Dock crash recovery happens before anything else, and
/// `portside --restore-dock` can restore and exit without showing any UI.
/// Whether Portside's own logo menu is in the menu bar.
enum PortsideMenuIcon {
    static let defaultsKey = "showsPortsideMenuIcon"
}

@main
enum PortsideMain {
    /// Kept alive for the life of the process.
    private static var signalSources: [DispatchSourceSignal] = []

    static func main() {
        if CommandLine.arguments.contains("--restore-dock") {
            exit(restoreDockCommand())
        }
        if let index = CommandLine.arguments.firstIndex(of: "--export-icon") {
            exit(exportIconCommand(argumentIndex: index))
        }
        if let index = CommandLine.arguments.firstIndex(of: "--install-update") {
            exit(UpdateChecker.installFromCommandLine(arguments: CommandLine.arguments, flagIndex: index))
        }
        if CommandLine.arguments.contains("--resave-settings") {
            exit(resaveSettingsCommand())
        }
        if CommandLine.arguments.contains("--check-updates") {
            exit(checkUpdatesCommand())
        }
        if let index = CommandLine.arguments.firstIndex(of: "--dump-debug") {
            exit(dumpDebugCommand(argumentIndex: index))
        }
        #if DEBUG
        if CommandLine.arguments.contains("--check-notch") {
            exit(MainActor.assumeIsolated { AgentNotchProbe.run() })
        }
        if let index = CommandLine.arguments.firstIndex(of: "--render-notch-previews"), index + 1 < CommandLine.arguments.count {
            exit(MainActor.assumeIsolated { AgentNotchProbe.render(to: CommandLine.arguments[index + 1]) })
        }
        if CommandLine.arguments.contains("--check-windows") {
            exit(MainActor.assumeIsolated { WindowRegistryProbe.run() })
        }
        if let index = CommandLine.arguments.firstIndex(of: "--render-visualizer"), index + 1 < CommandLine.arguments.count {
            exit(MainActor.assumeIsolated { MenuBarVisualizerDrawing.render(to: CommandLine.arguments[index + 1]) })
        }
        if let index = CommandLine.arguments.firstIndex(of: "--check-visualizer") {
            let bundle = index + 1 < CommandLine.arguments.count ? CommandLine.arguments[index + 1] : "com.spotify.client"
            exit(MusicLevelMeter.probe(bundle))
        }
        if CommandLine.arguments.contains("--check-chatgpt") {
            exit(MainActor.assumeIsolated { ChatGPTReplies.probe() })
        }
        if CommandLine.arguments.contains("--check-listeners") {
            exit(ListenerProbe.run())
        }
        if CommandLine.arguments.contains("--check-audio-levels") {
            exit(MainActor.assumeIsolated { AudioPlaybackProbe.run(capture: CommandLine.arguments.contains("--capture")) })
        }
        if let index = CommandLine.arguments.firstIndex(of: "--render-label-previews"), index + 1 < CommandLine.arguments.count {
            exit(MainActor.assumeIsolated { WidgetPreviews.renderLabels(to: CommandLine.arguments[index + 1]) })
        }
        if let index = CommandLine.arguments.firstIndex(of: "--render-widget-previews"), index + 1 < CommandLine.arguments.count {
            exit(MainActor.assumeIsolated { WidgetPreviews.render(to: CommandLine.arguments[index + 1]) })
        }
        #endif
        if let flag = CommandLine.arguments.firstIndex(of: "--print-usage") {
            exit(UsageFetcher.printAll(only: CommandLine.arguments.dropFirst(flag + 1).first))
        }
        // Same as Settings > Widgets > Agent Hooks.
        for (flag, action) in [("--install-agent-hooks", AgentHooks.install), ("--remove-agent-hooks", AgentHooks.uninstall)]
        where CommandLine.arguments.contains(flag) {
            do {
                try action()
                for target in AgentHooks.targets {
                    print("\(target.name): \(AgentHooks.status(target))")
                }
                exit(0)
            } catch {
                print("portside: \(error.localizedDescription)")
                exit(1)
            }
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--watch-native-dock"), flag + 1 < CommandLine.arguments.count,
           let pid = pid_t(CommandLine.arguments[flag + 1]) {
            NativeDock.runWatchdog(watching: pid)
        }
        CopyHandoff.runAtLaunch()
        NativeDock.recoverIfNeeded()
        installSignalHandlers()
        PortsideApp.main()
    }

    /// `portside --restore-dock`: restore from the backup file and exit.
    private static func restoreDockCommand() -> Int32 {
        do {
            switch try NativeDock.restore() {
            case .restored:
                print("Restored the macOS Dock from \(NativeDock.backupURL.path)")
            case .nothingToRestore:
                print("No backup at \(NativeDock.backupURL.path). Portside has not changed the macOS Dock.")
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("portside: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    /// `portside --resave-settings`: load dock.json and write it back through
    /// the normal save path (unknown keys kept, version stamped), then exit.
    /// Hidden; used to check preference retention without the UI.
    private static func resaveSettingsCommand() -> Int32 {
        do {
            try DockModel.load().save()
            print("Saved dock.json as \(AppInfo.version)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("portside: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    /// `portside --dump-debug [folder]`: the debug report Settings exports,
    /// without the running app's module states, zipped to the Desktop or
    /// `folder`. Permissions read are Terminal's, not Portside's.
    private static func dumpDebugCommand(argumentIndex: Int) -> Int32 {
        _ = NSApplication.shared
        let arguments = CommandLine.arguments
        let folder = argumentIndex + 1 < arguments.count && !arguments[argumentIndex + 1].hasPrefix("--")
            ? URL(fileURLWithPath: arguments[argumentIndex + 1])
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let files = MainActor.assumeIsolated {
            DebugDump.mainThreadFiles(report: Diagnostics.report(Diagnostics.Input(
                settings: Diagnostics.settings(DockModel.load()), modules: [], permissions: [],
                nativeDockBackup: NativeDock.backupExists, revealLatency: "Reveal latency: not measured outside the app"
            )))
        }
        let zip = folder.appendingPathComponent(DebugDump.defaultName())
        do {
            try DebugDump.write(files, to: zip)
            print(zip.path)
            return 0
        } catch {
            FileHandle.standardError.write(Data("portside: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    /// `portside --check-updates`: run the same check as the Settings button
    /// and print the result. Hidden; no UI, no install.
    private static func checkUpdatesCommand() -> Int32 {
        let done = DispatchSemaphore(value: 0)
        var result = UpdateCheckResult.notConfigured
        Task.detached {
            result = await UpdateChecker.check()
            done.signal()
        }
        done.wait()
        print(result.message)
        if case .failed = result { return 1 }
        return 0
    }

    /// `portside --export-icon <path.png>`: writes the app icon as a 1024px
    /// PNG and exits. Hidden; scripts/build-app.sh uses it for AppIcon.icns.
    private static func exportIconCommand(argumentIndex: Int) -> Int32 {
        let arguments = CommandLine.arguments
        guard argumentIndex + 1 < arguments.count else {
            FileHandle.standardError.write(Data("usage: portside --export-icon <path.png>\n".utf8))
            return 2
        }
        let url = URL(fileURLWithPath: arguments[argumentIndex + 1])
        do {
            try AppIcon.writePNG(to: url, pixels: 1024)
            print("Wrote \(url.path)")
            return 0
        } catch {
            FileHandle.standardError.write(Data("portside: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    /// Ctrl+C, `kill`, and closing the terminal would otherwise end the
    /// process without applicationWillTerminate. SIGKILL cannot be caught;
    /// the next launch's recovery covers it.
    private static func installSignalHandlers() {
        for (number, name) in [(SIGTERM, "SIGTERM"), (SIGINT, "SIGINT"), (SIGHUP, "SIGHUP")] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                WindowFitter.releaseForExit(reason: name)
                NativeDockController.restoreForExit(reason: name)
                CopyHandoff.relaunchIfNeeded()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }
}

/// SwiftUI app. There is no main window: the only scene is a tiny menu bar
/// item. All the real work happens in `AppDelegate` -> `DockEngine`.
struct PortsideApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    @AppStorage(PortsideMenuIcon.defaultsKey) private var showsMenuIcon = true

    var body: some Scene {
        MenuBarExtra(isInserted: $showsMenuIcon) {
            Text("Portside")
            Divider()
            UpdateMenuItem()
            Button("About Portside") {
                appDelegate.showAbout()
            }
            Button("Settings...") {
                appDelegate.runOpenSettingsCommand()
            }
            .keyboardShortcut(",")
            CommandCenterMenuItem { appDelegate.openCommandCenter() }
            Button("Add App to Dock...") {
                appDelegate.addApps()
            }
            HidingMenuItem(dockModel: appDelegate.dockModel)
            WidgetsMenu(dockModel: appDelegate.dockModel)
            PositionMenu(dockModel: appDelegate.dockModel)
            Divider()
            Button("Restore macOS Dock") {
                appDelegate.nativeDock.restoreFromMenu()
            }
            Divider()
            Button("Quit Portside") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        } label: {
            // Template image (brand mark, black with alpha): macOS tints it
            // for light, dark, and tinted menu bars. Icon only, so menu bar
            // managers like Bartender see a standard-width item.
            PortsideMenuBarLabel()
        }
    }
}

// MARK: - App Delegate

/// Checkbox per catalog widget.
private struct WidgetsMenu: View {
    @ObservedObject var dockModel: DockModel

    var body: some View {
        Menu("Widgets") {
            ForEach(WidgetCatalog.allKinds, id: \.self) { kind in
                if let info = WidgetCatalog.info(kind) {
                    Toggle(isOn: Binding(
                        get: { dockModel.widgetKinds.contains(kind) },
                        set: { dockModel.setWidget(kind, enabled: $0) }
                    )) {
                        Label { Text(info.name) } icon: { info.icon }
                    }
                }
            }
        }
    }
}

/// Shown only while the Command Center module is on.
private struct CommandCenterMenuItem: View {
    @ObservedObject private var status = CommandCenterStatus.shared
    let open: () -> Void

    var body: some View {
        if status.isEnabled {
            Button("Command Center", action: open)
        }
    }
}

/// Same wording as the native Dock's divider menu. The shortcut shown here
/// is the global Cmd+Option+D hotkey.
private struct HidingMenuItem: View {
    @ObservedObject var dockModel: DockModel

    var body: some View {
        Button(dockModel.autoHide ? "Turn Hiding Off" : "Turn Hiding On") {
            dockModel.setAutoHide(!dockModel.autoHide)
        }
        .keyboardShortcut("d", modifiers: [.command, .option])
    }
}

/// Quick position switch. Same model setter as the Settings picker.
private struct PositionMenu: View {
    @ObservedObject var dockModel: DockModel

    var body: some View {
        Picker("Position on Screen", selection: Binding(
            get: { dockModel.edge },
            set: { dockModel.setEdge($0) }
        )) {
            ForEach(DockEdge.allCases) { edge in
                Text(edge.title).tag(edge)
            }
        }
        .pickerStyle(.menu)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Created with the delegate so the menu bar scene can observe it.
    let dockModel = DockModel.load()
    lazy var nativeDock = NativeDockController(dockModel: dockModel)
    private var agentNotch: AgentNotch?
    private var menuBarVisualizer: MenuBarVisualizer?
    private var dockEngine: DockEngine?
    private var settings: SettingsWindowController?
    private var hideHotKey: HotKey?
    private var settingsHotKey: HotKey?
    private var settingsHotKeyObserver: AnyCancellable?
    private var menuBarIconObserver: AnyCancellable?
    private var commandCenter: CommandCenter?
    /// Command Center's window rows, given the window registry once the dock runs.
    @MainActor private lazy var openWindows = OpenWindowsProvider()
    private let permissions = PermissionGate()
    private lazy var commands = CommandRegistry(permissions: permissions)
    private lazy var modules = ModuleRegistry(commands: commands, permissions: permissions)
    /// Apple's on-device model; an isolated launch can pick the fake (see `FakeLocalModelProvider.fromEnvironment`).
    /// Server rows for Command Center; empty until a server search or Refresh.
    private let localServers = LocalServerStore()
    private let shortcutsService = ShortcutsService()
    private let menuBarService = MenuBarItemsService()
    private var menuBarReorder: MenuBarReorderService?
    private var menuBarLayout: MenuBarLayoutService?
    private var menuBarShelf: MenuBarShelf?
    private(set) var menuBarTriggers: MenuBarTriggerService?
    private var menuBarEnvironment: LiveMenuBarTriggerEnvironment?
    private var menuBarAssertionSurface: AssertionShelfSurface?
    @MainActor private lazy var menuBarLayoutFile = MenuBarSystemFiles.layoutGrant()
    @MainActor private lazy var menuBarAppListFile = MenuBarSystemFiles.appListGrant()
    private let intelligence = ModelRouter(provider: FakeLocalModelProvider.fromEnvironment() ?? AppleOnDeviceModelProvider())

    func applicationWillFinishLaunching(_ notification: Notification) {
        // An SPM executable has no bundle, so LSUIElement in Info.plist is
        // ignored. Accessory policy = no Dock icon, no menu bar takeover,
        // and we never become the active app on launch.
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar / edge-only: keep running when no titled windows are open
        // (otherwise AppKit may terminate a background `swift run` launch).
        ProcessInfo.processInfo.disableAutomaticTermination("portside dock")
        NSApp.applicationIconImage = AppIcon.image
        registerCommands()
        nativeDock.applyAtLaunch()
        BackgroundCursor.enable()
        let engine = DockEngine(dockModel: dockModel)
        dockEngine = engine
        registerSwitcher(registry: engine.windowRegistry)
        engine.onOpenSettings = { [weak self] in self?.runOpenSettingsCommand() }
        engine.start()
        agentNotch = AgentNotch(model: dockModel, widgets: engine.widgets)
        menuBarVisualizer = MenuBarVisualizer(model: dockModel, widgets: engine.widgets)
        UpdateMonitor.shared.start(model: dockModel)
        if dockModel.openSettingsOnLaunch {
            runOpenSettingsCommand()
        } else {
            // One shot, after launch's own work, so the first open is quick.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.settingsController()?.prepare()
            }
        }
        #if DEBUG
        MainActor.assumeIsolated { commandCenter?.showScreenshot() }
        #endif
        #if DEBUG
        #if DEBUG
        if ProcessInfo.processInfo.environment["PORTSIDE_BAR_DEMO"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [dockModel] in
                MenuBarOverflowPanel.demo.showDemo(look: dockModel.menuBarTriggers.look.panelLook(dock: dockModel.look))
            }
        }
        #endif
        // `PORTSIDE_OPEN_SETTINGS_AFTER=5`: opens Settings that many seconds
        // after launch, to profile opening it while another app is in front.
        if let delay = ProcessInfo.processInfo.environment["PORTSIDE_OPEN_SETTINGS_AFTER"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.runOpenSettingsCommand() }
        }
        #endif
        // The native Dock's own shortcut. If macOS's "Turn Dock hiding
        // on/off" shortcut is enabled it may take the keypress first.
        hideHotKey = HotKey(chord: .dockHiding, name: "Cmd+Option+D") { [weak self] in
            self?.toggleAutoHide()
        }
        // Re-register whenever Settings changes the chord (including Clear).
        settingsHotKeyObserver = dockModel.$settingsHotkey
            .receive(on: DispatchQueue.main)
            .sink { [weak self] chord in
                self?.registerSettingsHotKey(chord)
            }
    }

    /// Menu bar entry. The global shortcut toggles it the same way.
    func openCommandCenter() {
        MainActor.assumeIsolated { commandCenter?.open() }
    }

    private func registerSettingsHotKey(_ chord: HotkeyChord?) {
        settingsHotKey = nil
        guard let chord else { return }
        settingsHotKey = HotKey(chord: chord, name: "Open Settings \(chord.displayString)") { [weak self] in
            self?.runOpenSettingsCommand()
        }
    }

    private func registerCommands() {
        MainActor.assumeIsolated {
            permissions.register(AccessibilityPermissionAdapter())
            permissions.register(ScreenRecordingPermissionAdapter())
            permissions.register(CalendarPermissionAdapter())
            let core = PortsideCoreModule(
                isStarting: { [weak self] in self?.dockEngine == nil },
                openSettings: { [weak self] in self?.openSettings() },
                openSettingsPane: { [weak self] tab in self?.openSettings(tab: tab) },
                toggleDockHiding: { [weak self] in self?.toggleAutoHide() },
                showAbout: { [weak self] in self?.showAbout() },
                quit: { NSApp.terminate(nil) }
            )
            let rates = CurrencyRates(url: CurrencyRates.defaultURL)
            var answers = QuickAnswers()
            answers.rate = { rates.rate($0, $1) }
            let menuCommands = MenuCommandsProvider(), schedule = ScheduleProvider(), scripts = ScriptCommandsService.shared
            let personal = CommandCenterPersonalStore.shared
            let sources = CommandCenterSources(
                quicklinks: { [dockModel] in dockModel.commandCenterQuicklinks },
                applications: CommandCenterAppIndex(),
                runningApps: { [weak self] in
                    (self?.dockEngine?.runningApps.apps ?? []).compactMap(CommandCenterApp.init(running:))
                },
                history: .shared,
                servers: localServers,
                portLookup: PortLookup(router: intelligence),
                quickAnswers: answers,
                snippets: { SnippetStore.shared.snippets },
                shortcuts: shortcutsService,
                menuBar: menuBarService,
                files: FileIndexService.shared,
                clipboard: ClipboardService.shared,
                providers: [openWindows, menuCommands, schedule, scripts, rates],
                personal: personal,
                frontmostApp: {
                    let app = NSWorkspace.shared.frontmostApplication
                    return app == .current ? nil : app?.localizedName
                },
                look: { [dockModel] in personal.value.style.look(dock: dockModel.look, menuBar: dockModel.menuBarTriggers.look) },
                openWithApps: { [openWith = OpenWithApps()] path in openWith.apps(for: URL(fileURLWithPath: path)) }
            )
            let center = CommandCenter(commands: commands, moduleTitle: { [modules] namespace in
                modules.modules.first { $0.id.rawValue == namespace }?.title
            }, sources: sources)
            commandCenter = center
            personal.onChange = { [weak center] in center?.personalChanged() }
            CommandCenterStatus.shared.catalog = { [weak center] in center?.customizable() ?? [] }
            CommandCenterStatus.shared.copyPicked = { [weak center] in center?.copyPicked($0) }
            var actions = CommandCenterActions.live(quicklinks: { [dockModel] in dockModel.commandCenterQuicklinks }, snippets: { SnippetStore.shared.snippets })
            actions.customize = { [weak self] title in
                CommandCenterStatus.shared.customizeQuery = title
                self?.openSettings(tab: .commandCenter)
                self?.settings?.open(SettingsSearchEntry(.commandCenter, "Favorites, aliases and shortcuts", "Favorites, aliases and shortcuts", ""))
            }
            let commandCenterModule = CommandCenterModule(
                center: center,
                chords: dockModel.$commandCenterHotkey.eraseToAnyPublisher(),
                actions: actions
            )
            do {
                try modules.register(core)
                try modules.register(commandCenterModule)
                try modules.register(IntelligenceModule(router: intelligence))
                try modules.register(LocalServersModule(store: localServers, actions: .live))
                try modules.register(ShortcutsModule(service: shortcutsService))
                try modules.register(MenuBarModule(service: menuBarService))
                let shelf = makeMenuBarShelf()
                let environment = LiveMenuBarTriggerEnvironment(busy: { [weak self] in
                        (self?.menuBarLayout?.isBusy ?? false) || (self?.menuBarReorder?.isBusy ?? false)
                    }, editing: { [weak self] in
                        self?.menuBarLayout?.isEditing ?? false
                    })
                menuBarEnvironment = environment
                let triggers = MenuBarTriggerService(
                    shelf: shelf,
                    environment: environment,
                    probe: LiveMenuBarEmptyAreaProbe()
                )
                menuBarTriggers = triggers
                try modules.register(MenuBarShelfModule(shelf: shelf, triggers: triggers, settings: dockModel.$menuBarTriggers.eraseToAnyPublisher()))
                let reorder = MenuBarReorderService()
                menuBarReorder = reorder
                try modules.register(MenuBarReorderModule(service: reorder))
                let layout = MenuBarLayoutService(reorder: reorder, shelf: shelf)
                menuBarLayout = layout
                layout.persistAlwaysHidden = { [weak self] on in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        var next = self.dockModel.menuBarTriggers
                        next.alwaysHiddenEnabled = on
                        self.dockModel.setMenuBarTriggers(next)
                    }
                }
                if shelf.hidesByMembership {
                    layout.positionTable = MenuBarPositionTable(grant: menuBarLayoutFile)
                }
                layout.controlPlace = { [weak self] in
                    MainActor.assumeIsolated {
                        guard let frame = self?.menuBarAssertionSurface?.controlFrame,
                              let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) else { return nil }
                        let top = NSScreen.screens.first?.frame.maxY ?? 0
                        return (WindowManager.accessibilityRect(frame, primaryTop: top), screen.frame.minX...screen.frame.maxX)
                    }
                }
                layout.moveControl = { [weak self] in MainActor.assumeIsolated { self?.menuBarAssertionSurface?.moveControlToLeftEnd() } }
                // The icon was turned on.
                menuBarIconObserver = dockModel.$menuBarTriggers.map(\.look.controlIcon).removeDuplicates().dropFirst()
                    .receive(on: DispatchQueue.main)
                    .sink { [weak layout] _ in MainActor.assumeIsolated { layout?.keepControlAtEnd() } }
                layout.onGroupsChanged = { [weak self] in MainActor.assumeIsolated { self?.menuBarAssertionSurface?.groupsDidChange() } }
                triggers.beforeReveal = { [weak self, weak layout] in
                    MainActor.assumeIsolated {
                        // The Portside Bar never puts the items back on the real bar.
                        guard self?.dockModel.menuBarPresentation != .portsideBar else { return }
                        layout?.restoreOrderBeforeReveal()
                    }
                }
                layout.hiddenItemsUseMenuBar = { [weak self] in MainActor.assumeIsolated { self?.dockModel.menuBarPresentation != .portsideBar } }
                layout.movesRealItems = { [weak self] in MainActor.assumeIsolated { self?.dockModel.menuBarTriggers.arrangement != .manual } }
                try modules.register(MenuBarLayoutModule(service: layout))
                try modules.register(ClipboardModule(service: ClipboardService.shared))
                try modules.register(FilesModule(index: FileIndexService.shared, actions: .live))
                try modules.register(WindowManagerModule(manager: WindowManager(areas: { [weak self] in self?.windowAreas() ?? [] })))
                try modules.register(OpenWindowsModule(provider: openWindows))
                try modules.register(MenuCommandsModule(provider: menuCommands))
                try modules.register(ScheduleModule(provider: schedule))
                try modules.register(ScriptCommandsModule(service: scripts))
                try modules.register(CurrencyRatesModule(rates: rates))
                try modules.register(SnippetKeywordsModule(expander: SnippetKeywordExpander(snippets: { SnippetStore.shared.snippets })))
                modules.enableSaved(dockModel.modules, restricted: dockModel.restrictedMode)
            } catch {
                NSLog("portside: command registration failed: \(error)")
            }
        }
    }

    /// Every display's room for windows (clear of the menu bar and Portside's
    /// dock), left to right, in Accessibility coordinates.
    @MainActor private func windowAreas() -> [CGRect] {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return NSScreen.screens.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }.map { screen in
            WindowManager.accessibilityRect(dockEngine?.reservation.usableFrame(of: screen) ?? screen.visibleFrame, primaryTop: top)
        }
    }

    @MainActor private func makeMenuBarShelf() -> MenuBarShelf {
        let onToggle: () -> Void = { [weak self] in MainActor.assumeIsolated { _ = self?.menuBarTriggers?.activate(.control) } }
        let turnOff: () -> Void = { [weak self] in
            // After the menu closes: disabling removes the control that ran it.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.dockModel.setModuleEnabled(MenuBarShelfModule.moduleID, false)
                self.modules.disable(MenuBarShelfModule.moduleID)
            }
        }
        let usesAssertion = MenuBarAssertionOptIn.isEnabled()
        let onAlwaysHidden: () -> Void = { [weak self] in MainActor.assumeIsolated { self?.menuBarTriggers?.toggleAlwaysHidden() } }
        let available: () -> Bool = { [weak self] in MainActor.assumeIsolated { self?.menuBarTriggers?.alwaysHiddenAvailable ?? false } }
        let controlSurface = StatusItemShelfSurface(onToggle: onToggle, turnOff: turnOff, dividerMode: usesAssertion, onAlwaysHidden: onAlwaysHidden, alwaysHiddenAvailable: available)
        let surface: MenuBarShelfSurface
        do {
            // macOS 27 no longer reflows wide status items. Bridge or inputs
            // missing leaves the bar as it is and says why.
            controlSurface.extraMenuItems = { [weak self] in self?.menuBarLayout?.profileMenuItems() ?? [] }
            let assertionSurface = AssertionShelfSurface(
                base: controlSurface,
                bridge: LiveMenuBarAssertionBridge(),
                hidesByMembership: usesAssertion,
                assignments: { MenuBarLayoutStore(defaults: .standard).assignments },
                assign: { [weak self] bundle, section in MainActor.assumeIsolated { self?.menuBarLayout?.assignBundle(bundle, to: section) } },
                newItemsSection: { [weak self] in MainActor.assumeIsolated { self?.dockModel.menuBarTriggers.newItemsSection ?? .visible } },
                overflowAllowed: { [weak self] in MainActor.assumeIsolated { !(self?.menuBarLayout?.isEditing ?? false) } },
                presentation: { [weak self] in MainActor.assumeIsolated { self?.dockModel.menuBarPresentation ?? .menuBar } },
                barLocation: { [weak self] in MainActor.assumeIsolated { self?.dockModel.menuBarTriggers.barLocation ?? .dynamic } },
                barLook: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return MenuBarOverflowPanel.Look() }
                        return self.dockModel.menuBarTriggers.look.panelLook(dock: self.dockModel.look)
                    }
                },
                emptyClickToggles: { [weak self] in MainActor.assumeIsolated { self?.dockModel.menuBarTriggers.emptyClick ?? false } },
                dismissBar: { [weak self] in MainActor.assumeIsolated { _ = self?.menuBarTriggers?.activate(.control, action: .hide) } },
                freshSnapshot: { await MenuBarSnapshotCache.live.refresh().value },
                warmItems: { MenuBarSnapshotCache.live.warm() },
                itemsChanged: { MenuBarSnapshotCache.live.changed() },
                // From the trigger service, not the model: a setting's change
                // is published before the model's own value updates.
                method: { [weak self] in MainActor.assumeIsolated { self?.menuBarTriggers?.settings.hidingMethod ?? .standard } },
                nativeHider: usesAssertion ? MenuBarNativeHider(grant: menuBarAppListFile) : nil,
                developerHooks: usesAssertion && MenuBarAssertionOptIn.developerHooks(),
                onToggle: onToggle,
                turnOff: turnOff
            )
            assertionSurface.opensWithKeyboard = { [weak self] in self?.menuBarTriggers?.lastTrigger == .hotkey }
            assertionSurface.saveBarOrder = { [weak self] bundles, group in self?.menuBarLayout?.setBarOrder(bundles, group: group) }
            assertionSurface.openArrangeSettings = { [weak self] in self?.openSettings(tab: .menuBar) }
            assertionSurface.moveLegacyItem = { [weak self] id, section in
                Task { @MainActor [weak self] in
                    guard let layout = self?.menuBarLayout else { return }
                    await layout.refresh()
                    _ = await layout.drop(id, into: section)
                }
            }
            assertionSurface.onDeveloperGrant = { [weak self] in
                guard let self else { return }
                if !self.menuBarLayoutFile.isGranted { self.menuBarLayoutFile.request() }
                if !self.menuBarAppListFile.isGranted { self.menuBarAppListFile.request() }
                MenuBarSystemFiles.dumpSchema([("layout", self.menuBarLayoutFile), ("appList", self.menuBarAppListFile)], to: "/tmp/portside-file-schema.json")
            }
            menuBarAssertionSurface = assertionSurface
            surface = assertionSurface
        }
        let shelf = MenuBarShelf(surface: surface)
        menuBarShelf = shelf
        return shelf
    }

    /// After the engine exists, because the switcher is a client of its
    /// window registry. Enabled the same way `enableSaved` enables the rest.
    private func registerSwitcher(registry: WindowRegistry) {
        MainActor.assumeIsolated {
            openWindows.registry = registry
            var actions = SwitcherActions.live
            actions.openSelf = { [weak self] in self?.runOpenSettingsCommand() }
            let module = SwitcherModule(
                switcher: AppSwitcher(registry: registry, actions: actions,
                                      previews: WindowPreviewService(capturer: ScreenCaptureKitCapturer())),
                chords: dockModel.$switcherHotkey.eraseToAnyPublisher(),
                preferences: dockModel.switcherPreferences
            )
            do {
                try modules.register(module)
                if dockModel.modules.isEnabled(SwitcherModule.moduleID, required: false) {
                    modules.enable(SwitcherModule.moduleID)
                }
            } catch {
                NSLog("portside: switcher registration failed: \(error)")
            }
        }
    }

    func runOpenSettingsCommand() {
        Task { @MainActor [commands] in
            _ = await commands.execute(PortsideCoreModule.openSettingsCommand)
        }
    }

    func toggleAutoHide() {
        dockModel.setAutoHide(!dockModel.autoHide)
    }

    /// Clicking Portside's icon in the native Dock (it is there while
    /// Settings is open) brings Settings forward, like any app.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        runOpenSettingsCommand()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        WindowFitter.releaseForExit(reason: "applicationWillTerminate")
        agentNotch?.stop()
        MainActor.assumeIsolated { modules.stopAll() }
        UpdateMonitor.shared.stop()
        dockEngine?.stop()
        NativeDockController.restoreForExit(reason: "applicationWillTerminate")
        CopyHandoff.relaunchIfNeeded()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// A normal window, so Portside activates while it is open. The dock
    /// panel itself stays non-activating. `tab` picks the pane first.
    func openSettings(tab: SettingsTab? = nil) {
        guard let controller = settingsController() else { return }
        if let tab { controller.show(tab: tab) } else { controller.show() }
    }

    private func settingsController() -> SettingsWindowController? {
        if let settings { return settings }
        guard let dockEngine else { return nil }
        let controller = MainActor.assumeIsolated {
            SettingsWindowController(
                dockModel: dockModel, layout: dockEngine.layout, nativeDock: nativeDock, trash: dockEngine.trash,
                badges: dockEngine.badges, widgets: dockEngine.widgets,
                integrations: IntegrationSettings(registry: modules, permissions: permissions, model: dockModel, intelligence: intelligence, menuReorder: menuBarReorder, menuLayout: menuBarLayout, menuFiles: menuBarShelf?.hidesByMembership == true ? (menuBarLayoutFile, menuBarAppListFile) : nil, menuTriggers: menuBarTriggers)
            )
        }
        controller.onActivationPolicyChanged = { [weak dockEngine] in dockEngine?.activationPolicyChanged() }
        controller.onKeyFocusChanged = { [weak dockEngine] focused in
            dockEngine?.settingsKeyFocusChanged(focused)
        }
        controller.usableFrame = { [weak dockEngine] screen in
            dockEngine?.reservation.usableFrame(of: screen) ?? screen.visibleFrame
        }
        settings = controller
        return controller
    }

    /// The standard About panel with the brand icon, the version from
    /// BuildInfo (plus the short hash on unreleased builds), and credits.
    /// Activates Portside so the panel comes forward, like Settings.
    func showAbout() {
        let credits = NSMutableAttributedString(
            string: "by \(AppInfo.author)\n",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor]
        )
        credits.append(NSAttributedString(
            string: AppInfo.repoURL.absoluteString,
            attributes: [.font: NSFont.systemFont(ofSize: 11), .link: AppInfo.repoURL]
        ))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        credits.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: credits.length))
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: AppInfo.name,
            .applicationIcon: AppIcon.image,
            .applicationVersion: AppInfo.version,
            .version: AppInfo.buildSuffix ?? "",
            .credits: credits,
        ])
    }

    /// Pick one or more apps to pin. This is an explicit user action, so it
    /// is fine (and required) for Portside to activate to show the open panel.
    func addApps() {
        let model = dockModel
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.application]
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.prompt = "Add to Dock"
        NSApp.activate()
        guard picker.runModal() == .OK else { return }
        for url in picker.urls {
            if let app = PinnedApp(appURL: url) {
                model.pin(app)
            }
        }
    }
}
