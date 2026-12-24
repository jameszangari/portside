import AppKit
import Combine

/// Rows for every open window, found by title or app name. Reads through
/// the App Switcher's window registry, only while the panel is open.
@MainActor
final class OpenWindowsProvider: CommandCenterProvider {
    /// Set once the dock engine exists.
    var registry: WindowRegistry?
    var isActive = false
    private var release: (() -> Void)?
    private var subscription: AnyCancellable?

    func opened(changed: @escaping @MainActor () -> Void) {
        guard isActive, release == nil, let registry else { return }
        release = registry.addClient()
        subscription = registry.$snapshot.dropFirst().debounce(for: .milliseconds(60), scheduler: DispatchQueue.main).sink { _ in
            MainActor.assumeIsolated { changed() }
        }
    }

    func closed() {
        subscription = nil
        release?()
        release = nil
    }

    private static func key(_ id: WindowID) -> String { "\(id.app.pid)-\(id.app.generation)-\(id.serial)" }

    func items(query: String, registry commands: CommandRegistry) -> [CommandCenterItem] {
        guard isActive, let snapshot = registry?.snapshot else { return [] }
        let apps = Dictionary(snapshot.apps.map { ($0.key, $0) }) { first, _ in first }
        let reason = commands.reason(OpenWindowsModule.focusCommand)
        return snapshot.windows.compactMap { window in
            guard let app = apps[window.id.app], !window.title.isEmpty else { return nil }
            let key = Self.key(window.id)
            var item = CommandCenterItem(
                id: .session("window", key), kind: .window, title: window.title, subtitle: window.isMinimized ? "Minimized window" : "Window",
                symbolName: "macwindow", iconPath: NSRunningApplication(processIdentifier: window.id.app.pid).flatMap { AppLauncher.launchURL(for: $0) ?? $0.bundleURL }?.path,
                keywords: ["window", app.name], unavailableReason: reason, permissions: [PermissionScope.accessibility.description],
                invocation: CommandInvocation(command: OpenWindowsModule.focusCommand, input: .string(key)),
                primaryTitle: "Switch to Window", copyValue: window.title, copyTitle: "Copy Title"
            )
            item.detail = app.name
            return item
        }
    }

    /// Looks the window up again by its key, so a closed one is refused.
    func focus(_ key: String) async -> Result<String?, CommandFailure> {
        guard let registry, let window = registry.snapshot.windows.first(where: { Self.key($0.id) == key }),
              let target = registry.focusTarget(window.id) else { return .failure(CommandFailure(reason: "That window has closed.")) }
        return await withCheckedContinuation { continuation in
            WindowFocuser.focus(target) { result in
                switch result {
                case .focused: continuation.resume(returning: .success(nil))
                case .gone: continuation.resume(returning: .failure(CommandFailure(reason: "That window has closed.")))
                case .refused: continuation.resume(returning: .failure(CommandFailure(reason: "That window would not come forward.")))
                }
            }
        }
    }
}

/// The optional `openWindows` module. Off by default; needs Accessibility.
@MainActor
final class OpenWindowsModule: PortsideModule {
    static let moduleID = ModuleID("openWindows")!
    static let focusCommand = CommandID("openWindows.focus")!

    let id = OpenWindowsModule.moduleID
    let title = "Open Windows"
    let summary = "Find any open window by its title and switch to it."
    let fallback = "Apps are still listed, and switch to their front window."
    let dependencies: [ModuleDependency] = [.module(CommandCenterModule.moduleID), .permission(.accessibility)]
    private let provider: OpenWindowsProvider

    init(provider: OpenWindowsProvider) { self.provider = provider }

    func commands() -> [CommandDescriptor] {
        [CommandDescriptor(id: Self.focusCommand, title: "Switch to Window", symbolName: "macwindow", input: .string(maxLength: 80),
                           requiredPermissions: [.accessibility]) { [provider] input in
            guard case .string(let key) = input else { return .failure(CommandFailure(reason: "No window given.")) }
            return await provider.focus(key)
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
