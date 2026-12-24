import AppKit
import ApplicationServices

/// One enabled command in the front app's menus.
struct MenuCommand: @unchecked Sendable {
    let title: String
    /// "File › Export"
    let path: String
    /// "⇧⌘E", nil for none.
    let shortcut: String?
    fileprivate let element: AXUIElement
}

/// Reads an app's menus through public Accessibility without opening them.
enum MenuCommandReader {
    private static let queue = DispatchQueue(label: "com.james.portside.menucommands", qos: .userInitiated)
    static let limit = 1500
    /// A very large or slow app gives what was read by then.
    static let budget: TimeInterval = 2
    private static let names = [kAXTitleAttribute, kAXEnabledAttribute, kAXChildrenAttribute, "AXMenuItemCmdChar", "AXMenuItemCmdModifiers"]

    static func read(pid: pid_t) async -> [MenuCommand] {
        await withCheckedContinuation { done in queue.async { done.resume(returning: commands(pid: pid)) } }
    }

    static func press(_ command: MenuCommand) {
        queue.async { AXUIElementPerformAction(command.element, kAXPressAction as CFString) }
    }

    private static func commands(pid: pid_t) -> [MenuCommand] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, AXWindowSource.axTimeout)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar) == .success, let bar,
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        var found: [MenuCommand] = []
        let deadline = Date().addingTimeInterval(budget)
        // The first menu is Apple's.
        for menu in children(bar as! AXUIElement).dropFirst() {
            walk(menu, path: [], depth: 0, deadline: deadline, into: &found)
        }
        return found
    }

    private static func walk(_ element: AXUIElement, path: [String], depth: Int, deadline: Date, into found: inout [MenuCommand]) {
        guard depth < 5, found.count < limit, Date() < deadline else { return }
        let values = attributes(element)
        let title = (values[kAXTitleAttribute] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let inside = values[kAXChildrenAttribute] as? [AXUIElement] ?? []
        if inside.isEmpty {
            guard !title.isEmpty, !path.isEmpty, values[kAXEnabledAttribute] as? Bool ?? true else { return }
            found.append(MenuCommand(title: title, path: path.joined(separator: " › "),
                                     shortcut: shortcut(values["AXMenuItemCmdChar"] as? String, values["AXMenuItemCmdModifiers"] as? Int), element: element))
            return
        }
        // Each menu or submenu holds one AXMenu, whose children are the rows.
        for menu in inside {
            for row in children(menu) { walk(row, path: title.isEmpty ? path : path + [title], depth: depth + 1, deadline: deadline, into: &found) }
        }
    }

    /// Bits: 1 Shift, 2 Option, 4 Control, 8 no Command.
    static func shortcut(_ character: String?, _ modifiers: Int?) -> String? {
        guard let character, !character.isEmpty, character != " " else { return nil }
        let flags = modifiers ?? 0
        return (flags & 4 != 0 ? "⌃" : "") + (flags & 2 != 0 ? "⌥" : "") + (flags & 1 != 0 ? "⇧" : "") + (flags & 8 == 0 ? "⌘" : "") + character.uppercased()
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func attributes(_ element: AXUIElement) -> [String: CFTypeRef] {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(), &values) == .success,
              let list = values as? [CFTypeRef], list.count == names.count else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(names, list))
    }
}

/// `menu` and some words: the commands of the app you are in. Read once per
/// session, when first asked for; picked ones are pressed after the panel closed.
@MainActor
final class MenuCommandsProvider: CommandCenterProvider {
    static let prefixes = ["menu"]
    static let resultLimit = 50
    var isActive = false
    private var commands: [MenuCommand]?
    private var loading = false
    private var session = 0
    private var changed: (@MainActor () -> Void)?
    private var appName = ""

    func opened(changed: @escaping @MainActor () -> Void) {
        closed()
        self.changed = changed
    }

    func closed() {
        session += 1
        commands = nil
        loading = false
        changed = nil
    }

    func answers(_ query: String) -> Bool { isActive && CommandCenterPrefix.text(after: Self.prefixes, in: query) != nil }

    func items(query: String, registry: CommandRegistry) -> [CommandCenterItem] {
        guard isActive, let text = CommandCenterPrefix.text(after: Self.prefixes, in: query) else { return [] }
        load()
        let reason = registry.reason(MenuCommandsModule.pressCommand)
        let terms = CommandCenterRanker.terms(text)
        let key = CommandCenterRanker.answerKey(query)
        let matches = (commands ?? []).enumerated().compactMap { index, command -> (index: Int, command: MenuCommand, rank: Int)? in
            let title = CommandCenterRanker.words(CommandCenterRanker.normalize(command.title))
            if terms.allSatisfy({ term in title.contains { $0.hasPrefix(term) } }) { return (index, command, 0) }
            let all = title + CommandCenterRanker.words(CommandCenterRanker.normalize(command.path))
            return terms.allSatisfy { term in all.contains { $0.hasPrefix(term) } } ? (index, command, 1) : nil
        }.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.prefix(Self.resultLimit)
        return matches.enumerated().map { order, match in
            var item = CommandCenterItem(
                id: .session("menu", String(match.index)), kind: .menuItem, title: match.command.title,
                subtitle: match.command.shortcut ?? appName, symbolName: "filemenu.and.selection", unavailableReason: reason,
                permissions: [PermissionScope.accessibility.description],
                invocation: CommandInvocation(command: MenuCommandsModule.pressCommand, input: .integer(match.index)),
                primaryTitle: "Choose", copyValue: match.command.title, copyTitle: "Copy Title"
            )
            item.detail = match.command.path
            item.answers = key
            item.answerOrder = order
            return item
        }
    }

    private func load() {
        guard commands == nil, !loading, let app = NSWorkspace.shared.frontmostApplication, let pid = WindowManager.frontmostOther() else { return }
        loading = true
        appName = app.localizedName ?? ""
        let mine = session
        Task { [weak self] in
            let read = await MenuCommandReader.read(pid: pid)
            guard let self, self.session == mine else { return }
            self.loading = false
            self.commands = read
            self.changed?()
        }
    }

    func press(_ index: Int) -> Result<String?, CommandFailure> {
        guard let commands, commands.indices.contains(index) else { return .failure(CommandFailure(reason: "That menu changed. Search again.")) }
        let command = commands[index]
        DispatchQueue.main.asyncAfter(deadline: .now() + PasteService.delay) { MenuCommandReader.press(command) }
        return .success(nil)
    }
}

/// The optional `menuCommands` module. Off by default; needs Accessibility.
@MainActor
final class MenuCommandsModule: PortsideModule {
    static let moduleID = ModuleID("menuCommands")!
    static let pressCommand = CommandID("menuCommands.press")!

    let id = MenuCommandsModule.moduleID
    let title = "App Menus"
    let summary = "Type menu to search the menus of the app you are in."
    let fallback = "Menus work the same from the menu bar."
    let dependencies: [ModuleDependency] = [.module(CommandCenterModule.moduleID), .permission(.accessibility)]
    private let provider: MenuCommandsProvider

    init(provider: MenuCommandsProvider) { self.provider = provider }

    func commands() -> [CommandDescriptor] {
        [CommandDescriptor(id: Self.pressCommand, title: "Choose Menu Command", symbolName: "filemenu.and.selection", input: .integer(0...MenuCommandReader.limit),
                           requiredPermissions: [.accessibility]) { [provider] input in
            guard case .integer(let index) = input else { return .failure(CommandFailure(reason: "No command given.")) }
            return provider.press(index)
        }]
    }

    func start(_ context: ModuleContext) throws {
        provider.isActive = true
        context.onStop { [provider] in
            MainActor.assumeIsolated {
                provider.isActive = false
                provider.closed()
            }
        }
    }
}
