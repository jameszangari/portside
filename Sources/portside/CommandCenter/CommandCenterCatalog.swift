import AppKit
import os.log

/// An app Command Center can open: from the installed-app scan or a
/// running instance.
struct CommandCenterApp: Equatable, Sendable {
    let path: String
    let bundleIdentifier: String?
    let name: String
    /// The running instance, nil for one found on disk.
    var pid: pid_t?

    var resultID: CommandCenterResultID { .application(bundleIdentifier: bundleIdentifier, path: path) }

    init(path: String, bundleIdentifier: String?, name: String) {
        self.path = path
        self.bundleIdentifier = bundleIdentifier
        self.name = name
    }

    init?(running app: NSRunningApplication) {
        guard let url = app.bundleURL else { return nil }
        let fallback = url.deletingPathExtension().lastPathComponent
        self.init(path: url.path, bundleIdentifier: app.bundleIdentifier, name: app.localizedName ?? fallback)
        pid = app.processIdentifier
    }
}

/// Where Command Center's results come from besides the command registry.
/// Every part is optional, so a test can build a snapshot from fixtures.
struct CommandCenterSources {
    var quicklinks: @MainActor () -> [Quicklink] = { [] }
    var applications: CommandCenterAppIndex?
    var runningApps: @MainActor () -> [CommandCenterApp] = { [] }
    var history: CommandCenterHistory?
    var now: () -> Date = Date.init
    /// Listener snapshot for server rows; nil leaves only the status row.
    var servers: LocalServerStore?
    /// Natural-language and numeric port lookup; nil adds no lookup row.
    var portLookup: PortLookup?
    /// Calculator and emoji rows made from the query; nil adds none.
    var quickAnswers: QuickAnswers?
    var snippets: @MainActor () -> [Snippet] = { [] }
    /// Apple Shortcuts rows and their listing; nil adds none.
    var shortcuts: ShortcutsService?
    /// Menu bar item rows (search and open); nil adds none.
    var menuBar: MenuBarItemsService?
    /// File name search over the chosen folders; nil adds none.
    var files: FileIndexService?
    /// Apps that can open a file path, for Open With. Empty adds no such actions.
    /// Clipboard history rows for `clip` queries; nil adds none.
    var clipboard: ClipboardService?
    /// Windows, menus, events, scripts: see `CommandCenterProvider`.
    var providers: [any CommandCenterProvider] = []
    /// Favorites, aliases, shortcuts, hidden rows; nil applies none.
    var personal: CommandCenterPersonalStore?
    /// The app a paste goes to, by name.
    var frontmostApp: @MainActor () -> String? = { nil }
    /// The Dock's or menu bar's look, as chosen; nil for system glass.
    var look: @MainActor () -> DockLook? = { nil }
    var openWithApps: @MainActor (String) -> [URL] = { _ in [] }
}

/// Builds the snapshot Command Center opens with: registry commands without
/// input, Settings panes, quicklinks, apps, local servers and the port lookup. Each provider gets its own
/// result ID prefix (see `CommandCenterResultID`), and every row runs a
/// registry command, so availability and permissions come from the registry.
@MainActor
enum CommandCenterCatalog {
    static func items(registry: CommandRegistry, moduleTitle: (String) -> String?, sources: CommandCenterSources, query: String = "") -> [CommandCenterItem] {
        // The refresh command is the Local Servers status row instead.
        var items = commandItems(registry.descriptors.filter { $0.id != LocalServersModule.refreshCommand }, moduleTitle: moduleTitle)
        items += settingsItems(openPane: registry.descriptor(for: PortsideCoreModule.openSettingsPaneCommand))
        items += quicklinkItems(sources.quicklinks(), open: registry.descriptor(for: CommandCenterModule.openQuicklinkCommand))
        items += clipboardItems(sources.clipboard?.results(for: query) ?? [], query: query, now: sources.now(),
                                copy: registry.descriptor(for: ClipboardModule.copyCommand),
                                delete: registry.descriptor(for: ClipboardModule.deleteCommand))
        items += fileItems(sources.files?.results(for: query) ?? [], open: registry.descriptor(for: FilesModule.openCommand),
                           reveal: registry.descriptor(for: FilesModule.revealCommand),
                           openWith: registry.descriptor(for: FilesModule.openWithCommand), apps: sources.openWithApps)
        items += shortcutItems(sources.shortcuts?.rows ?? [], run: registry.descriptor(for: ShortcutsModule.runCommand))
        items += menuBarItems(sources.menuBar?.rows ?? [], press: registry.descriptor(for: MenuBarModule.pressCommand))
        items += snippetItems(sources.snippets(), copy: registry.descriptor(for: CommandCenterModule.copySnippetCommand))
        items += applicationItems(
            installed: sources.applications?.apps ?? [],
            running: sources.runningApps(),
            open: registry.descriptor(for: CommandCenterModule.openAppCommand),
            offersAppActions: registry.descriptor(for: SystemCommands.quitApp) != nil
        )
        items += serverItems(sources.servers, registry: registry, moduleTitle: moduleTitle, answering: answer(sources.portLookup))
        if let lookup = lookupItem(sources.portLookup, store: sources.servers, refresh: registry.descriptor(for: LocalServersModule.refreshCommand)) {
            items.append(lookup)
        }
        items += sources.quickAnswers?.items(query: query, copy: registry.descriptor(for: CommandCenterModule.copyTextCommand)) ?? []
        for provider in sources.providers { items += provider.items(query: query, registry: registry) }
        if let personal = sources.personal?.value {
            items += [SystemCommands.volumeItem(registry)] + SystemPanes.items(registry) + toolItems(sources, registry: registry)
            items += fallbackItems(personal.webSearch, links: sources.quicklinks(), registry: registry)
            items = personalized(personal.applied(to: items), personal: personal, app: sources.frontmostApp(), registry: registry)
        }
        guard let history = sources.history, !history.isEmpty else { return items }
        let now = sources.now()
        return items.map { item in
            var item = item
            item.usage = history.score(item.id, now: now)
            return item
        }
    }

    /// Commands that take no input. Parameterized ones (open an app, a pane,
    /// a quicklink) are reached through their own rows instead.
    static func commandItems(_ descriptors: [CommandDescriptor], moduleTitle: (String) -> String?) -> [CommandCenterItem] {
        descriptors.filter { $0.input == .none }.map { descriptor in
            var item = CommandCenterItem(
                id: descriptor.id,
                title: descriptor.title,
                subtitle: descriptor.group ?? moduleTitle(descriptor.id.namespace) ?? descriptor.id.namespace,
                symbolName: descriptor.symbolName,
                keywords: descriptor.keywords,
                unavailableReason: descriptor.unavailableReason(),
                permissions: descriptor.requiredPermissions.map(\.description)
            )
            item.invocation.confirmation = descriptor.confirmation()
            return item
        }
    }

    /// Rows that start a tool by typing its first word.
    private static func toolItems(_ sources: CommandCenterSources, registry: CommandRegistry) -> [CommandCenterItem] {
        var items = [
            CommandCenterItem.tool("emoji", title: "Search Emoji", symbol: "face.smiling", keywords: ["symbols", "smiley"], types: "emoji",
                                   reason: registry.reason(CommandCenterModule.copyTextCommand)),
            CommandCenterItem.tool("define", title: "Define Word", symbol: "character.book.closed", keywords: ["dictionary", "meaning"], types: "define",
                                   reason: registry.reason(CommandCenterModule.copyTextCommand)),
        ]
        func add(_ command: CommandID, _ item: (String?) -> CommandCenterItem) {
            // One that is off is left out, not listed as broken.
            if registry.descriptor(for: command) != nil, registry.reason(command) == nil { items.append(item(nil)) }
        }
        add(ClipboardModule.copyCommand) { .tool("clipboard", title: "Clipboard History", symbol: "doc.on.clipboard", keywords: ["paste", "copied"], types: "clip", reason: $0) }
        add(OpenWindowsModule.focusCommand) { .tool("windows", title: "Switch Windows", symbol: "macwindow.on.rectangle", keywords: ["open windows"], types: "window", reason: $0) }
        add(MenuCommandsModule.pressCommand) { .tool("menus", title: "Search App Menus", symbol: "filemenu.and.selection", keywords: ["menu items"], types: "menu", reason: $0) }
        add(ScheduleModule.openCommand) { .tool("schedule", title: "My Schedule", symbol: "calendar", keywords: ["calendar", "agenda"], types: "schedule", reason: $0) }
        return items
    }

    /// Offered last for any query: the web, then up to three quicklinks that
    /// take one. Nothing leaves the Mac until one is picked.
    static func fallbackItems(_ engine: WebSearchEngine, links: [Quicklink], registry: CommandRegistry) -> [CommandCenterItem] {
        func row(_ key: String, _ title: String, _ invocation: CommandInvocation, order: Int, reason: String?) -> CommandCenterItem {
            var item = CommandCenterItem(id: .session("web", key), kind: .webSearch, title: title, subtitle: "Web", symbolName: "globe", unavailableReason: reason,
                                         invocation: invocation, primaryTitle: "Search", copyValue: "", copyTitle: "Copy")
            item.isFallback = true
            item.answerOrder = order
            item.argument = CommandCenterArgument(title: "\(title) for “{text}”", prompt: "")
            return item
        }
        var items: [CommandCenterItem] = []
        if engine != .off {
            items.append(row(engine.rawValue, "Search \(engine.title)", CommandInvocation(command: CommandCenterModule.webSearchCommand, input: .string(engine.rawValue)),
                             order: 0, reason: registry.reason(CommandCenterModule.webSearchCommand)))
        }
        for (index, link) in links.filter({ QuicklinkTemplate.takesQuery($0.url) }).prefix(3).enumerated() {
            guard case .success = QuicklinkTemplate.validate(link.url) else { continue }
            items.append(row(link.id.uuidString, "Search \(link.title)", CommandInvocation(command: CommandCenterModule.openQuicklinkCommand, input: .string(link.id.uuidString)),
                             order: index + 1, reason: registry.reason(CommandCenterModule.openQuicklinkCommand)))
        }
        return items
    }

    /// Paste and favorite actions, added once the rows are final.
    private static func personalized(_ items: [CommandCenterItem], personal: CommandCenterPersonal, app: String?, registry: CommandRegistry) -> [CommandCenterItem] {
        let canPersonalize = registry.descriptor(for: CommandCenterModule.favoriteCommand) != nil
        let canPaste = registry.descriptor(for: CommandCenterModule.pasteTextCommand) != nil
        let pastes = personal.returnPastes && PasteService.unavailableReason == nil
        let pasteTitle = app.map { "Paste in \($0)" } ?? "Paste"
        return items.map { item in
            var item = item
            if canPaste, let paste = item.paste, item.unavailableReason == nil {
                if pastes {
                    item.moreActions.insert(CommandCenterItemAction(title: item.primaryTitle, symbolName: "doc.on.doc", invocation: item.invocation, shortcut: "⌘⇧C"), at: 0)
                    item.invocation = paste
                    item.primaryTitle = pasteTitle
                } else {
                    item.moreActions.insert(CommandCenterItemAction(title: pasteTitle, symbolName: "arrow.down.doc", invocation: paste, shortcut: "⌘⇧V"), at: 0)
                }
            }
            guard canPersonalize, !item.kind.isSession else { return item }
            let id = CommandInput.string(item.id.rawValue)
            item.moreActions += [
                CommandCenterItemAction(title: item.favoriteOrder == nil ? "Add to Favorites" : "Remove from Favorites", symbolName: item.favoriteOrder == nil ? "star" : "star.slash",
                                        invocation: CommandInvocation(command: CommandCenterModule.favoriteCommand, input: id, staysOpen: true), shortcut: "⌘D"),
                CommandCenterItemAction(title: "Set Alias or Shortcut…", symbolName: "keyboard",
                                        invocation: CommandInvocation(command: CommandCenterModule.customizeCommand, input: .string(item.title)), shortcut: "⌘,"),
                CommandCenterItemAction(title: "Hide from Results", symbolName: "eye.slash",
                                        invocation: CommandInvocation(command: CommandCenterModule.hideCommand, input: id, staysOpen: true)),
            ]
            return item
        }
    }

    static func settingsItems(openPane: CommandDescriptor?) -> [CommandCenterItem] {
        let reason = unavailableReason(openPane)
        return SettingsTab.allCases.map { tab in
            CommandCenterItem(
                id: .settings(tab.rawValue),
                kind: .settings,
                title: "\(tab.title) Settings",
                subtitle: "Settings",
                symbolName: tab.symbol,
                keywords: ["settings", "preferences"],
                unavailableReason: reason,
                permissions: openPane?.requiredPermissions.map(\.description) ?? [],
                invocation: CommandInvocation(command: PortsideCoreModule.openSettingsPaneCommand, input: .string(tab.rawValue)),
                primaryTitle: "Open in Settings",
                copyValue: CommandCenterResultID.settings(tab.rawValue).rawValue,
                copyTitle: "Copy Result ID"
            )
        }
    }

    static func quicklinkItems(_ links: [Quicklink], open: CommandDescriptor?) -> [CommandCenterItem] {
        let reason = unavailableReason(open)
        return links.map { link in
            var problem: String?
            var host: [String] = []
            switch QuicklinkTemplate.validate(link.url) {
            case .success(let url): host = url.host.map { [$0] } ?? []
            case .failure(let error): problem = error.message
            }
            var item = CommandCenterItem(
                id: .quicklink(link.id),
                kind: .quicklink,
                title: link.title,
                subtitle: "Quicklink",
                symbolName: "link",
                keywords: ["link", "quicklink"] + host,
                unavailableReason: problem ?? reason,
                invocation: CommandInvocation(command: CommandCenterModule.openQuicklinkCommand, input: .string(link.id.uuidString)),
                primaryTitle: "Open Link",
                copyValue: link.url,
                copyTitle: "Copy URL"
            )
            if problem == nil, QuicklinkTemplate.takesQuery(link.url) {
                item.argument = CommandCenterArgument(title: "\(link.title): {text}", prompt: "Type what to look for, then press Return.")
            }
            return item
        }
    }

    /// Copied text for a `clip` query, newest first. Return copies it back
    /// (nothing is pasted); Cmd+K deletes it. Never kept in history.
    static func clipboardItems(_ entries: [ClipboardEntry], query: String, now: Date,
                               copy: CommandDescriptor?, delete: CommandDescriptor?) -> [CommandCenterItem] {
        let reason = unavailableReason(copy)
        let key = CommandCenterRanker.answerKey(query)
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return entries.enumerated().map { order, entry in
            var item = CommandCenterItem(
                id: .clipboard(entry.id),
                kind: .clipboard,
                title: entry.title.isEmpty ? "(blank)" : entry.title,
                subtitle: "Clipboard",
                symbolName: "doc.on.clipboard",
                keywords: [],
                unavailableReason: reason,
                invocation: CommandInvocation(command: ClipboardModule.copyCommand, input: .string(entry.id.uuidString)),
                primaryTitle: "Copy to Clipboard",
                copyValue: "",
                copyTitle: "Copy to Clipboard"
            )
            item.detail = "\(formatter.localizedString(for: entry.date, relativeTo: now)) · \(entry.text.count) characters"
            item.answers = key
            item.answerOrder = order
            item.paste = CommandInvocation(command: ClipboardModule.pasteCommand, input: .string(entry.id.uuidString))
            switch entry.kind {
            case .text:
                item.preview = .text(String(entry.text.prefix(5000)))
                if ColorText.parse(entry.text) != nil {
                    item.swatch = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if entry.link != nil {
                    item.symbolName = "link"
                }
            case .image:
                item.symbolName = "photo"
                item.preview = .clipboardImage(entry.id)
                item.detail = formatter.localizedString(for: entry.date, relativeTo: now)
            case .files:
                item.symbolName = "doc"
                item.iconPath = entry.files.first
                item.preview = .files(entry.files)
                item.detail = formatter.localizedString(for: entry.date, relativeTo: now)
            }
            if entry.pinned { item.subtitle = "Pinned" }
            item.facts = [
                CommandCenterFact(label: "Kind", value: entry.kind.title),
                CommandCenterFact(label: "Copied", value: entry.date.formatted(date: .abbreviated, time: .standard)),
                CommandCenterFact(label: "Length", value: "\(entry.text.count) characters"),
                CommandCenterFact(label: "Text", value: String(entry.text.prefix(1000)) + (entry.text.count > 1000 ? "…" : "")),
            ]
            if unavailableReason(delete) == nil {
                item.moreActions = [CommandCenterItemAction(
                    title: entry.pinned ? "Unpin" : "Pin", symbolName: entry.pinned ? "pin.slash" : "pin",
                    invocation: CommandInvocation(command: ClipboardModule.pinCommand, input: .string(entry.id.uuidString), staysOpen: true), shortcut: "⌘⇧P"
                ), CommandCenterItemAction(
                    title: "Delete from History", symbolName: "trash",
                    invocation: CommandInvocation(command: ClipboardModule.deleteCommand, input: .string(entry.id.uuidString), staysOpen: true), shortcut: "⌘⇧X"
                )]
            }
            return item
        }
    }

    /// Matches for the query in the chosen folders. Return opens the file;
    /// Cmd+K shows it in Finder. Both re-check the path against the roots.
    static func fileItems(_ files: [FileEntry], open: CommandDescriptor?, reveal: CommandDescriptor?,
                          openWith: CommandDescriptor? = nil, apps: (String) -> [URL] = { _ in [] }) -> [CommandCenterItem] {
        let reason = unavailableReason(open)
        let revealReason = unavailableReason(reveal)
        return files.map { file in
            var item = CommandCenterItem(
                id: .file(file.path),
                kind: .file,
                title: file.name,
                subtitle: file.isDirectory ? "Folder" : "File",
                symbolName: file.isDirectory ? "folder" : "doc",
                iconPath: file.path,
                keywords: [],
                unavailableReason: reason,
                invocation: CommandInvocation(command: FilesModule.openCommand, input: .string(file.path)),
                primaryTitle: file.isDirectory ? "Open Folder" : "Open File",
                copyValue: file.path,
                copyTitle: "Copy Path"
            )
            item.detail = FileEntry.abbreviated((file.path as NSString).deletingLastPathComponent)
            item.previewable = !file.isDirectory
            item.moreActions = [CommandCenterItemAction(
                title: "Show in Finder", symbolName: "folder",
                invocation: CommandInvocation(command: FilesModule.revealCommand, input: .string(file.path)),
                shortcut: CommandCenterItemAction.revealShortcut
            )]
            if revealReason != nil && reason == nil { item.moreActions = [] }
            // One row per app that can open it, default first. Only an app path
            // goes in the invocation; the file is checked again when it runs.
            if openWithReason(openWith) == nil, reason == nil {
                for app in apps(file.path) {
                    item.moreActions.append(CommandCenterItemAction(
                        title: "Open With \(OpenWithApps.name(app))", symbolName: "arrow.up.forward.app",
                        invocation: CommandInvocation(
                            command: FilesModule.openWithCommand,
                            input: .string(app.path + String(FilesModule.openWithSeparator) + file.path)
                        )
                    ))
                }
            }
            return item
        }
    }

    private static func openWithReason(_ descriptor: CommandDescriptor?) -> String? { unavailableReason(descriptor) }

    /// One row per listed shortcut. Return runs it through the registry by
    /// identifier; it is never run from the query.
    static func shortcutItems(_ shortcuts: [ShortcutInfo], run: CommandDescriptor?) -> [CommandCenterItem] {
        let reason = unavailableReason(run)
        return shortcuts.map { shortcut in
            CommandCenterItem(
                id: .shortcut(shortcut.id),
                kind: .shortcut,
                title: shortcut.name,
                subtitle: "Shortcut",
                symbolName: "bolt.fill",
                keywords: ["shortcut", "shortcuts", "automation"],
                unavailableReason: reason,
                invocation: CommandInvocation(command: ShortcutsModule.runCommand, input: .string(shortcut.id.uuidString)),
                primaryTitle: "Run Shortcut",
                copyValue: shortcut.id.uuidString,
                copyTitle: "Copy Shortcut ID"
            )
        }
    }

    /// One row per pressable menu bar item. Return opens it through the
    /// registry by key; it is never opened from the query.
    static func menuBarItems(_ listed: [MenuBarItem], press: CommandDescriptor?) -> [CommandCenterItem] {
        let reason = unavailableReason(press)
        return listed.map { item in
            CommandCenterItem(
                id: .menuBarItem(item.id),
                kind: .menuBarItem,
                title: item.displayTitle,
                subtitle: item.title.isEmpty ? "Menu bar item" : "\(item.ownerName) menu bar item",
                symbolName: "menubar.rectangle",
                keywords: ["menu bar", "status", "menu extra", item.ownerName],
                unavailableReason: reason,
                permissions: [PermissionScope.accessibility.description],
                invocation: CommandInvocation(command: MenuBarModule.pressCommand, input: .string(item.id)),
                primaryTitle: "Open Menu Bar Item",
                copyValue: item.id,
                copyTitle: "Copy Item ID"
            )
        }
    }

    /// One row per snippet. Return copies it through the registry by ID, so
    /// the text never travels in the invocation.
    static func snippetItems(_ snippets: [Snippet], copy: CommandDescriptor?) -> [CommandCenterItem] {
        let reason = unavailableReason(copy)
        return snippets.map { snippet in
            var item = CommandCenterItem(
                id: .snippet(snippet.id),
                kind: .snippet,
                title: snippet.title,
                subtitle: "Snippet",
                symbolName: "text.alignleft",
                keywords: ["snippet", "text", "paste"],
                unavailableReason: snippet.isEmpty ? "This snippet is empty." : reason,
                invocation: CommandInvocation(command: CommandCenterModule.copySnippetCommand, input: .string(snippet.id.uuidString)),
                primaryTitle: "Copy Snippet",
                copyValue: "",
                copyTitle: "Copy Snippet"
            )
            // The title already shows the first line when there is no name.
            item.paste = CommandInvocation(command: CommandCenterModule.pasteSnippetCommand, input: .string(snippet.id.uuidString))
            if !snippet.keyword.isEmpty { item.keywords.append(snippet.keyword) }
            if SnippetTemplate.takesQuery(snippet.text) {
                item.argument = CommandCenterArgument(title: "\(snippet.title): {text}", prompt: "Type the text to put in, then press Return.")
            }
            item.detail = snippet.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : snippet.preview()
            item.facts = [
                CommandCenterFact(label: "Kind", value: "Snippet"),
                CommandCenterFact(label: "Length", value: "\(snippet.text.count) characters"),
                CommandCenterFact(label: "Text", value: String(snippet.text.prefix(1000)) + (snippet.text.count > 1000 ? "…" : "")),
            ]
            return item
        }
    }

    /// Installed apps, marked when running, plus running apps the scan did
    /// not find (built elsewhere, on another volume). One row per result ID.
    static func applicationItems(installed: [CommandCenterApp], running: [CommandCenterApp], open: CommandDescriptor?, offersAppActions: Bool = false) -> [CommandCenterItem] {
        let reason = unavailableReason(open)
        var runningByID: [CommandCenterResultID: CommandCenterApp] = [:]
        for app in running where runningByID[app.resultID] == nil { runningByID[app.resultID] = app }
        var seen = Set<CommandCenterResultID>()
        var items: [CommandCenterItem] = []
        for app in installed + running where seen.insert(app.resultID).inserted {
            // A running copy opens the instance that is running.
            let live = runningByID[app.resultID]
            let path = live?.path ?? app.path
            let fileName = URL(fileURLWithPath: app.path).deletingPathExtension().lastPathComponent
            var item = CommandCenterItem(
                id: app.resultID,
                kind: .application,
                title: app.name,
                subtitle: live == nil ? "Application" : "Running",
                symbolName: "app",
                iconPath: path,
                keywords: fileName == app.name ? [] : [fileName],
                unavailableReason: reason,
                invocation: CommandInvocation(command: CommandCenterModule.openAppCommand, input: .string(path)),
                primaryTitle: live == nil ? "Open Application" : "Switch to App",
                copyValue: app.bundleIdentifier ?? path,
                copyTitle: app.bundleIdentifier == nil ? "Copy Path" : "Copy Bundle Identifier"
            )
            if reason == nil, offersAppActions {
                item.moreActions = [CommandCenterItemAction(title: "Show in Finder", symbolName: "folder",
                                                            invocation: CommandInvocation(command: SystemCommands.revealApp, input: .string(path)), shortcut: CommandCenterItemAction.revealShortcut)]
                if let pid = live?.pid, app.bundleIdentifier != "com.apple.finder" { item.moreActions += SystemCommands.appActions(pid: pid, name: app.name) }
            }
            items.append(item)
        }
        return items
    }

    /// The query a port lookup answers and its port, once there is a port to show.
    private static func answer(_ lookup: PortLookup?) -> (key: String, port: UInt16)? {
        guard let state = lookup?.current, case .port(let port, _) = state.phase else { return nil }
        return (state.key, port)
    }

    private static func unavailableReason(_ descriptor: CommandDescriptor?) -> String? {
        guard let descriptor else { return "This build cannot open it." }
        return descriptor.unavailableReason()
    }
}

// MARK: - Installed apps

/// Installed apps from the standard Applications folders, scanned off the
/// main thread. Nothing scans until Command Center opens; each open starts a
/// background rescan (skipped while one runs or within 30 s of the last), so
/// opening never waits on the disk and the list catches up a moment later.
@MainActor
final class CommandCenterAppIndex {
    nonisolated static let rescanInterval: TimeInterval = 30
    /// A pathological folder cannot make the scan unbounded.
    nonisolated static let scanLimit = 4000

    private(set) var apps: [CommandCenterApp] = []
    private var scanning = false
    private var lastScan: Date?
    private let roots: [URL]
    private let logger = Logger(subsystem: "com.james.portside", category: "CommandCenter")

    init(roots: [URL] = CommandCenterAppIndex.defaultRoots) {
        self.roots = roots
    }

    nonisolated static var defaultRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            "/Applications", "/Applications/Utilities",
            "/System/Applications", "/System/Applications/Utilities",
            "/System/Library/CoreServices/Applications",
            // Safari lives here; the one in /Applications is a hidden link.
            "/System/Cryptexes/App/System/Applications",
        ].map { URL(fileURLWithPath: $0) } + [home.appendingPathComponent("Applications")]
    }

    /// `changed` runs on the main actor when the list differs from before.
    func refresh(now: Date = Date(), changed: @escaping @MainActor () -> Void) {
        guard !scanning else { return }
        if let lastScan, now.timeIntervalSince(lastScan) < Self.rescanInterval { return }
        scanning = true
        let roots = roots
        Task.detached(priority: .utility) { [weak self] in
            let found = CommandCenterAppIndex.scan(roots)
            await self?.finishScan(found, changed: changed)
        }
    }

    private func finishScan(_ found: [CommandCenterApp], changed: @MainActor () -> Void) {
        scanning = false
        lastScan = Date()
        guard found != apps else { return }
        logger.info("command center: \(found.count) installed apps")
        apps = found
        changed()
    }

    /// Top-level apps of each root plus one folder down (`/Applications/Xcode
    /// Tools/…`). First root wins for a bundle ID; output sorted by path.
    nonisolated static func scan(_ roots: [URL]) -> [CommandCenterApp] {
        let files = FileManager.default
        var seen = Set<CommandCenterResultID>()
        var found: [CommandCenterApp] = []
        func add(_ url: URL) {
            guard found.count < scanLimit else { return }
            let plist = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
            let bundleID = plist?["CFBundleIdentifier"] as? String
            var name = files.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
            let app = CommandCenterApp(path: url.path, bundleIdentifier: bundleID, name: name)
            if seen.insert(app.resultID).inserted { found.append(app) }
        }
        func children(_ url: URL) -> [URL] {
            let list = (try? files.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            return list.sorted { $0.path < $1.path }
        }
        for root in roots {
            for child in children(root) {
                if child.pathExtension == "app" {
                    add(child)
                } else if (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    for nested in children(child) where nested.pathExtension == "app" { add(nested) }
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}
