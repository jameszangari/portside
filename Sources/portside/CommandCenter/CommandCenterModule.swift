import AppKit
import Combine

/// What the Command Center commands do outside Portside. Injected so tests
/// never launch an app or open a link.
struct CommandCenterActions {
    /// Launch or bring forward the app at this bundle URL. nil on success,
    /// otherwise the reason it failed.
    var openApplication: @MainActor (URL) async -> String?
    /// Opens an already validated URL. false when macOS refused.
    var openURL: @MainActor (URL) -> Bool
    var quicklinks: @MainActor () -> [Quicklink]
    /// Puts plain text on the pasteboard. false when it could not.
    var copyText: @MainActor (String) -> Bool = { _ in false }
    var snippets: @MainActor () -> [Snippet] = { [] }
    /// The copied text, for `{clipboard}`.
    var clipboardText: @MainActor () -> String? = { nil }
    /// ⌘V to the app you are in, once the panel is gone.
    var paste: @MainActor () -> Void = {}
    var pasteUnavailableReason: () -> String? = { nil }
    /// Mac-wide commands; nil registers none (tests).
    var system: SystemActions?
    var personal: CommandCenterPersonalStore?
    /// Opens Settings on aliases and shortcuts, looking for this title.
    var customize: @MainActor (String) -> Void = { _ in }
    /// The path is an existing directory (an .app bundle is one).
    var bundleExists: (String) -> Bool = { path in
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Opens through `AppLauncher`, the dock tiles' path, so a running app
    /// unhides and comes forward and a stopped one launches.
    @MainActor static func live(quicklinks: @escaping @MainActor () -> [Quicklink], snippets: @escaping @MainActor () -> [Snippet] = { [] }) -> CommandCenterActions {
        CommandCenterActions(
            openApplication: { url in
                guard let app = PinnedApp(appURL: url) else { return "Not an app." }
                let apps = NSWorkspace.shared.runningApplications
                // By id too: Steam runs from a folder other than its app.
                let running = apps.first { $0.bundleURL?.standardizedFileURL == url.standardizedFileURL }
                    ?? apps.first { $0.bundleIdentifier != nil && $0.bundleIdentifier == app.bundleIdentifier }
                return await withCheckedContinuation { continuation in
                    AppLauncher.open(app, running: running) { _, error in
                        continuation.resume(returning: error?.localizedDescription)
                    }
                }
            },
            openURL: { NSWorkspace.shared.open($0) },
            quicklinks: quicklinks,
            copyText: { text in
                NSPasteboard.general.clearContents()
                let done = NSPasteboard.general.setString(text, forType: .string)
                // A snippet or result Portside copied is not clipboard history.
                ClipboardService.shared.noteOwnWrite(changeCount: NSPasteboard.general.changeCount)
                return done
            },
            snippets: snippets,
            clipboardText: { NSPasteboard.general.string(forType: .string) },
            paste: { PasteService.pasteSoon() },
            pasteUnavailableReason: { MainActor.assumeIsolated { PasteService.unavailableReason } },
            system: .live,
            personal: .shared
        )
    }

    static let none = CommandCenterActions(openApplication: { _ in "Not available." }, openURL: { _ in false }, quicklinks: { [] })
}

/// The optional `commandCenter` module. Off by default like every optional
/// module: until it is turned on in Settings > Command Center, no shortcut is
/// registered and the menu bar item is hidden. Running, it keeps the global
/// shortcut in step with `commandCenterHotkey`. Its two commands open an
/// app and a quicklink, so those rows run through the registry like any
/// other and are unavailable while the module is off.
@MainActor
final class CommandCenterModule: PortsideModule {
    static let moduleID = ModuleID("commandCenter")!
    static let openAppCommand = CommandID("commandCenter.openApp")!
    static let openQuicklinkCommand = CommandID("commandCenter.openQuicklink")!
    static let copyTextCommand = CommandID("commandCenter.copyText")!
    static let copySnippetCommand = CommandID("commandCenter.copySnippet")!
    static let pasteTextCommand = CommandID("commandCenter.pasteText")!
    static let pasteSnippetCommand = CommandID("commandCenter.pasteSnippet")!
    static let webSearchCommand = CommandID("commandCenter.webSearch")!
    static let favoriteCommand = CommandID("commandCenter.toggleFavorite")!
    static let hideCommand = CommandID("commandCenter.hideResult")!
    static let customizeCommand = CommandID("commandCenter.customize")!
    /// Longest text a copy or paste of an answer takes.
    static let copyLimit = 4000

    let id = CommandCenterModule.moduleID
    let title = "Command Center"
    let summary = "Open apps, find things and run commands from one search box, with a keyboard shortcut."
    let fallback = "Every command stays in the menu bar menu, the dock and Settings."
    /// A Carbon hotkey is not key interception and reads no data.
    let isSensitive = false

    private let center: CommandCenter
    private let chords: AnyPublisher<HotkeyChord?, Never>
    private let actions: CommandCenterActions

    /// `chords` publishes the saved shortcut, current value first.
    init(center: CommandCenter, chords: AnyPublisher<HotkeyChord?, Never>, actions: CommandCenterActions = .none) {
        self.center = center
        self.chords = chords
        self.actions = actions
    }

    /// The saved snippet for an input of its ID and any text typed after it,
    /// with its placeholders filled.
    private static func snippetText(_ input: CommandInput, _ actions: CommandCenterActions) -> Result<String, CommandFailure> {
        // The ID, never text: only a saved snippet can be used, as plain text.
        guard case .string(let raw) = input else { return .failure(CommandFailure(reason: "No snippet given.")) }
        let (value, typed) = CommandCenterArgument.split(raw)
        guard let id = UUID(uuidString: value), let snippet = actions.snippets().first(where: { $0.id == id }) else {
            return .failure(CommandFailure(reason: "That snippet was removed."))
        }
        guard !snippet.isEmpty else { return .failure(CommandFailure(reason: "This snippet is empty.")) }
        return .success(SnippetTemplate.fill(snippet.text, query: typed, clipboard: actions.clipboardText()))
    }

    private static let noCopy = CommandFailure(reason: "macOS would not take the text.")

    func commands() -> [CommandDescriptor] {
        basics() + tools() + (actions.system.map(SystemCommands.commands) ?? [])
    }

    private func tools() -> [CommandDescriptor] {
        let resultID = CommandInputSchema.string(maxLength: 4200)
        var list = [
            CommandDescriptor(id: Self.pasteTextCommand, title: "Paste Text", symbolName: "arrow.down.doc", input: .string(maxLength: Self.copyLimit),
                              unavailableReason: actions.pasteUnavailableReason) { [actions] input in
                guard case .string(let text) = input, !text.isEmpty, actions.copyText(text) else { return .failure(Self.noCopy) }
                actions.paste()
                return .success(nil)
            },
            CommandDescriptor(id: Self.pasteSnippetCommand, title: "Paste Snippet", symbolName: "arrow.down.doc", input: .string(maxLength: 37 + CommandCenterArgument.maxLength),
                              unavailableReason: actions.pasteUnavailableReason) { [actions] input in
                switch Self.snippetText(input, actions) {
                case .failure(let failure): return .failure(failure)
                case .success(let text):
                    guard actions.copyText(text) else { return .failure(Self.noCopy) }
                    actions.paste()
                    return .success(nil)
                }
            },
            CommandDescriptor(id: Self.webSearchCommand, title: "Search the Web", symbolName: "globe", input: .string(maxLength: 40 + CommandCenterArgument.maxLength)) { [actions] input in
                guard case .string(let raw) = input else { return .failure(CommandFailure(reason: "Nothing to search for.")) }
                let (engine, text) = CommandCenterArgument.split(raw)
                guard let url = WebSearchEngine(rawValue: engine)?.url(for: text ?? "") else { return .failure(CommandFailure(reason: "Nothing to search for.")) }
                return actions.openURL(url) ? .success(nil) : .failure(CommandFailure(reason: "macOS could not open your browser."))
            },
            CommandDescriptor(id: SystemPanes.openCommand, title: "Open System Settings Pane", symbolName: "gear", input: .string(maxLength: 100)) { [actions] input in
                guard case .string(let id) = input, let url = SystemPanes.url(id) else { return .failure(CommandFailure(reason: "There is no such pane.")) }
                return actions.openURL(url) ? .success(nil) : .failure(CommandFailure(reason: "System Settings did not open."))
            },
        ]
        guard let personal = actions.personal else { return list }
        func target(_ input: CommandInput) -> CommandCenterResultID? {
            guard case .string(let raw) = input else { return nil }
            return CommandCenterResultID(rawValue: raw)
        }
        let unknown = CommandFailure(reason: "That result cannot be saved.")
        list += [
            CommandDescriptor(id: Self.favoriteCommand, title: "Favorite", symbolName: "star", input: resultID) { input in
                guard let id = target(input) else { return .failure(unknown) }
                let had = personal.value.favorites.contains(id.rawValue)
                let has = personal.toggleFavorite(id)
                if had == has { return .failure(CommandFailure(reason: "You already have \(CommandCenterPersonal.favoriteLimit) favorites. Remove one first.")) }
                return .success(has ? "Added to Favorites." : "Removed from Favorites.")
            },
            CommandDescriptor(id: Self.hideCommand, title: "Hide from Results", symbolName: "eye.slash", input: resultID) { input in
                guard let id = target(input) else { return .failure(unknown) }
                personal.setHidden(true, for: id)
                return .success("Hidden. Show it again in Settings > Command Center.")
            },
            CommandDescriptor(id: Self.customizeCommand, title: "Set Alias or Shortcut", symbolName: "keyboard", input: .string(maxLength: 500)) { [actions] input in
                guard case .string(let title) = input else { return .failure(unknown) }
                actions.customize(title)
                return .success(nil)
            },
        ]
        return list
    }

    private func basics() -> [CommandDescriptor] {
        [
            CommandDescriptor(
                id: Self.openAppCommand,
                title: "Open Application",
                keywords: ["launch", "switch"],
                symbolName: "app",
                input: .string(maxLength: 4096),
                handler: { [actions] input in
                    guard case .string(let path) = input else { return .failure(CommandFailure(reason: "No app given.")) }
                    let url = URL(fileURLWithPath: path).standardizedFileURL
                    guard path.hasPrefix("/"), url.pathExtension == "app" else {
                        return .failure(CommandFailure(reason: "Not an app."))
                    }
                    guard actions.bundleExists(url.path) else {
                        return .failure(CommandFailure(reason: "\(url.deletingPathExtension().lastPathComponent) is no longer at \(url.deletingLastPathComponent().path)."))
                    }
                    if let problem = await actions.openApplication(url) { return .failure(CommandFailure(reason: problem)) }
                    return .success(nil)
                }
            ),
            CommandDescriptor(
                id: Self.copyTextCommand,
                title: "Copy Text",
                keywords: ["clipboard", "calculator", "emoji"],
                symbolName: "doc.on.doc",
                input: .string(maxLength: Self.copyLimit),
                handler: { [actions] input in
                    // Plain text only: a calculator result or one emoji. Never run or opened.
                    guard case .string(let text) = input, !text.isEmpty else {
                        return .failure(CommandFailure(reason: "Nothing to copy."))
                    }
                    return actions.copyText(text) ? .success(nil) : .failure(CommandFailure(reason: "macOS would not take the text."))
                }
            ),
            CommandDescriptor(
                id: Self.copySnippetCommand,
                title: "Copy Snippet",
                keywords: ["clipboard", "text"],
                symbolName: "text.alignleft",
                input: .string(maxLength: 37 + CommandCenterArgument.maxLength),
                handler: { [actions] input in
                    switch Self.snippetText(input, actions) {
                    case .failure(let failure): return .failure(failure)
                    case .success(let text): return actions.copyText(text) ? .success(nil) : .failure(Self.noCopy)
                    }
                }
            ),
            CommandDescriptor(
                id: Self.openQuicklinkCommand,
                title: "Open Quicklink",
                keywords: ["link", "url"],
                symbolName: "link",
                input: .string(maxLength: 37 + CommandCenterArgument.maxLength),
                handler: { [actions] input in
                    // The ID, never a URL: only a saved quicklink can open.
                    guard case .string(let raw) = input else { return .failure(CommandFailure(reason: "No quicklink given.")) }
                    let (value, typed) = CommandCenterArgument.split(raw)
                    guard let id = UUID(uuidString: value), let link = actions.quicklinks().first(where: { $0.id == id }) else {
                        return .failure(CommandFailure(reason: "That quicklink was removed."))
                    }
                    switch QuicklinkTemplate.fill(link.url, query: typed, clipboard: actions.clipboardText()) {
                    case .failure(let problem):
                        return .failure(CommandFailure(reason: problem.message))
                    case .success(let url):
                        return actions.openURL(url) ? .success(nil) : .failure(CommandFailure(reason: "macOS could not open \(link.title)."))
                    }
                }
            ),
        ]
    }

    func start(_ context: ModuleContext) throws {
        center.setEnabled(true)
        let subscription = chords.sink { [center] chord in
            MainActor.assumeIsolated { center.setHotkey(chord) }
        }
        context.onStop { [center] in
            subscription.cancel()
            MainActor.assumeIsolated { center.setEnabled(false) }
        }
    }
}
