import AppKit
import os.log

/// One script in the person's folder, described by comment lines at its top.
/// The format is Raycast's (`# @raycast.title Deploy`), so those scripts work
/// unchanged; `@portside.` is read the same way.
struct ScriptCommand: Equatable, Sendable {
    enum Mode: String, Sendable { case silent, compact, fullOutput }

    var path: String
    var title: String
    var package: String?
    var summary: String?
    var mode = Mode.compact
    var emoji: String?
    /// Placeholder of the first argument, nil when it takes none.
    var argument: String?
    var argumentIsRequired = true
    var needsConfirmation = false
    var isExecutable = true

    static let headerBytes = 8192

    /// nil without a title: an ordinary file in the folder is not a command.
    static func parse(_ header: String, path: String, isExecutable: Bool) -> ScriptCommand? {
        var fields: [String: String] = [:]
        for line in header.split(whereSeparator: \.isNewline).prefix(80) {
            guard let mark = ["@raycast.", "@portside."].compactMap({ line.range(of: $0) }).first else { continue }
            let rest = line[mark.upperBound...]
            let name = String(rest.prefix { $0.isLetter || $0.isNumber })
            let value = rest.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, fields[name] == nil { fields[name] = value }
        }
        guard let title = fields["title"], !title.isEmpty else { return nil }
        var script = ScriptCommand(path: path, title: String(title.prefix(100)))
        script.package = fields["packageName"].flatMap { $0.isEmpty ? nil : String($0.prefix(60)) }
        script.summary = fields["description"].flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }
        // `inline` refreshes on a timer in Raycast; here it runs when picked.
        script.mode = fields["mode"].flatMap(Mode.init) ?? .compact
        if let icon = fields["icon"], icon.count <= 2, icon.unicodeScalars.contains(where: \.properties.isEmoji) { script.emoji = icon }
        if let raw = fields["argument1"], let data = raw.data(using: .utf8),
           let argument = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            script.argument = argument["placeholder"] as? String ?? "text"
            script.argumentIsRequired = !(argument["optional"] as? Bool ?? false)
        }
        script.needsConfirmation = fields["needsConfirmation"] == "true"
        script.isExecutable = isExecutable
        return script
    }

    /// Runs the file itself (its first line names the interpreter), in its
    /// own folder. The typed text is one argument, never part of a shell line.
    func invocation(text: String?) -> LsofInvocation {
        LsofInvocation(
            executableURL: URL(fileURLWithPath: path), arguments: text.map { [$0] } ?? [],
            environment: ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8", "USER": NSUserName()],
            currentDirectoryURL: URL(fileURLWithPath: path).deletingLastPathComponent()
        )
    }

    /// Terminal colors and cursor codes removed.
    static func plain(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Finds and runs the scripts in one chosen folder. Listed when the panel
/// opens; run only when picked, one at a time, for at most 60 seconds.
@MainActor
final class ScriptCommandsService: ObservableObject, CommandCenterProvider {
    static let shared = ScriptCommandsService(url: ScriptCommandsService.defaultURL)
    nonisolated static let listLimit = 200
    static let limits = LsofLimits(deadline: .seconds(60), killGrace: .seconds(2), stdoutCap: 256 << 10, stderrCap: 64 << 10)

    @Published private(set) var folder: String?
    @Published private(set) var scripts: [ScriptCommand] = []
    var isActive = false {
        didSet { if !isActive { runTask?.cancel(); output = nil } }
    }
    /// The last full-output run of this panel session.
    private var output: (path: String, text: String)?
    private var runTask: Task<LsofRun, Never>?
    private var changed: (@MainActor () -> Void)?
    private let url: URL?
    private let runner: ShortcutsProcessRunner
    private let logger = Logger(subsystem: "com.james.portside", category: "CommandCenter")

    private struct File: Codable { var folder: String? }

    init(url: URL?, runner: @escaping ShortcutsProcessRunner = { await LsofRunner.run($0, limits: $1) }) {
        self.url = url
        self.runner = runner
        if let url, let data = try? Data(contentsOf: url) { folder = (try? JSONDecoder().decode(File.self, from: data))?.folder }
    }

    nonisolated static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("com.james.portside").appendingPathComponent("command-center-scripts.json")
    }

    func setFolder(_ path: String?) {
        folder = path
        scripts = []
        if let url {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(File(folder: path)).write(to: url, options: .atomic)
            } catch {
                logger.error("scripts folder not saved: \(error.localizedDescription, privacy: .public)")
            }
        }
        refresh()
    }

    nonisolated static func scan(_ folder: String) -> [ScriptCommand] {
        let files = FileManager.default
        let root = URL(fileURLWithPath: folder)
        guard let list = files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [ScriptCommand] = []
        var seen = 0
        for case let file as URL in list {
            seen += 1
            if list.level > 3 { list.skipDescendants() }
            guard seen < 2000, found.count < listLimit else { break }
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true, let handle = try? FileHandle(forReadingFrom: file) else { continue }
            let data = (try? handle.read(upToCount: ScriptCommand.headerBytes)) ?? Data()
            try? handle.close()
            if let script = ScriptCommand.parse(String(decoding: data, as: UTF8.self), path: file.path, isExecutable: files.isExecutableFile(atPath: file.path)) { found.append(script) }
        }
        return found.sorted { ($0.title.lowercased(), $0.path) < ($1.title.lowercased(), $1.path) }
    }

    func refresh() {
        guard isActive, let folder else { return }
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { ScriptCommandsService.scan(folder) }.value
            guard let self, self.folder == folder, found != self.scripts else { return }
            self.scripts = found
            self.changed?()
        }
    }

    func opened(changed: @escaping @MainActor () -> Void) {
        output = nil
        self.changed = changed
        refresh()
    }

    func closed() { changed = nil }

    func items(query: String, registry: CommandRegistry) -> [CommandCenterItem] {
        guard isActive else { return [] }
        let reason = registry.reason(ScriptCommandsModule.runCommand)
        return scripts.map { script in
            var invocation = CommandInvocation(command: ScriptCommandsModule.runCommand, input: .string(script.path))
            invocation.opensDetails = script.mode == .fullOutput
            invocation.staysOpen = script.mode == .fullOutput
            if script.needsConfirmation { invocation.confirmation = "Run \(script.title)?" }
            var item = CommandCenterItem(
                id: .script(script.path), kind: .script, title: script.title, subtitle: script.package ?? "Script", symbolName: "terminal",
                keywords: ["script", script.package ?? ""], unavailableReason: script.isExecutable ? reason : "Make this file executable first (chmod +x).",
                invocation: invocation, primaryTitle: "Run Script", copyValue: script.path, copyTitle: "Copy Path"
            )
            item.detail = script.summary
            item.glyph = script.emoji
            item.argument = script.argument.map {
                CommandCenterArgument(title: "\(script.title): {text}", prompt: "Type \($0), then press Return.", isRequired: script.argumentIsRequired)
            }
            if let output, output.path == script.path { item.facts = [CommandCenterFact(label: "Output", value: output.text)] }
            return item
        }
    }

    /// Only a script found in the folder runs; the text is its one argument.
    func run(_ input: String) async -> Result<String?, CommandFailure> {
        let (path, text) = CommandCenterArgument.split(input)
        guard let script = scripts.first(where: { $0.path == path }), let folder, FileAccess.realPath(path)?.hasPrefix((FileAccess.realPath(folder) ?? folder) + "/") == true else {
            return .failure(CommandFailure(reason: "That script is no longer in your folder."))
        }
        guard runTask == nil else { return .failure(CommandFailure(reason: "Another script is still running.")) }
        let task = Task { [runner] in await runner(script.invocation(text: text), Self.limits) }
        runTask = task
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        runTask = nil
        let shown = ScriptCommand.plain(result.stdout)
        switch result.termination {
        case .exited(0):
            if script.mode == .fullOutput {
                output = (path, shown.isEmpty ? "It finished without any output." : shown)
                changed?()
                return .success(nil)
            }
            let last = shown.split(whereSeparator: \.isNewline).last.map(String.init)
            return .success(script.mode == .silent && last == nil ? "\(script.title) finished" : String((last ?? "\(script.title) finished").prefix(200)))
        case .exited(let status):
            let last = ScriptCommand.plain(result.stderr).split(whereSeparator: \.isNewline).last.map(String.init)
            return .failure(CommandFailure(reason: last.map { String($0.prefix(200)) } ?? "\(script.title) stopped with status \(status)."))
        case .timedOut: return .failure(CommandFailure(reason: "\(script.title) took longer than a minute and was stopped."))
        case .launchFailed: return .failure(CommandFailure(reason: "\(script.title) did not start. Check its first line (#!)."))
        case .signaled, .canceled: return .failure(CommandFailure(reason: "\(script.title) was stopped."))
        }
    }
}

/// The optional `scripts` module. Off by default and held off by restricted
/// mode: a script can do anything you can.
@MainActor
final class ScriptCommandsModule: PortsideModule {
    static let moduleID = ModuleID("scripts")!
    static let runCommand = CommandID("scripts.run")!

    let id = ScriptCommandsModule.moduleID
    let title = "Script Commands"
    let summary = "Run your own scripts by name. Scripts made for Raycast work too."
    let fallback = "Your scripts still run from Terminal."
    let dependencies: [ModuleDependency] = [.module(CommandCenterModule.moduleID)]
    private let service: ScriptCommandsService

    init(service: ScriptCommandsService) { self.service = service }

    func commands() -> [CommandDescriptor] {
        [CommandDescriptor(id: Self.runCommand, title: "Run Script", symbolName: "terminal", input: .string(maxLength: 4096 + CommandCenterArgument.maxLength)) { [service] input in
            guard case .string(let raw) = input else { return .failure(CommandFailure(reason: "No script given.")) }
            return await service.run(raw)
        }]
    }

    func start(_ context: ModuleContext) throws {
        service.isActive = true
        service.refresh()
        context.onStop { [service] in MainActor.assumeIsolated { service.isActive = false } }
    }
}
