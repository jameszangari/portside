import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings > Command Center: quicklinks, snippets, searchable folders and
/// search history, one fold each. Edits save as you type; a link that does
/// not pass `QuicklinkURL` is kept and says why, here and in its row.
struct CommandCenterLibraryFolds: View {
    @ObservedObject var dockModel: DockModel
    @ObservedObject var integrations: IntegrationSettings
    @ObservedObject var history: CommandCenterHistory
    @ObservedObject var snippets: SnippetStore
    @ObservedObject var files: FileIndexService
    @State private var folderProblem: String?

    var body: some View {
        SettingsFold("Quicklinks", symbol: "link", summary: count(dockModel.commandCenterQuicklinks.count, "link", none: "Open a web page by a name you give it")) {
            Text("Give a web or email link a name, then type the name to open it. Put `{query}` in a link to type what goes there: https://example.com/search?q={query}. `{clipboard}` puts in what you last copied.").helperStyle()
            ForEach(dockModel.commandCenterQuicklinks) { link in
                QuicklinkRow(link: link, dockModel: dockModel)
            }
            Button("Add Quicklink") { dockModel.addQuicklink() }
                .disabled(dockModel.commandCenterQuicklinks.count >= Quicklink.listLimit)
        }
        SettingsFold("Snippets", symbol: "text.quote", summary: count(snippets.snippets.count, "snippet", none: "Text you use often, ready to copy")) {
            Text("Save text you use often. Type its name to copy it. Kept only on this Mac.").helperStyle()
            ModuleRows(integrations: integrations, ids: [SnippetKeywordsModule.moduleID])
            ForEach(snippets.snippets) { snippet in
                SnippetRow(snippet: snippet, store: snippets)
            }
            Button("Add Snippet") { snippets.add() }
                .disabled(snippets.isFull)
            if !snippets.snippets.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Filled in for you")
                    SettingsKeyHints(hints: SnippetTemplate.placeholders.map { ($0.token, $0.meaning) })
                }
            }
        }
        SettingsFold("Searchable folders", symbol: "folder.badge.questionmark", summary: count(files.roots.count, "folder", none: "Choose where to look for files")) {
            Text("Only file names inside these folders are searched, never what is in the files.").helperStyle()
            if !files.roots.isEmpty, !files.isActive {
                Label {
                    Text("Not searched yet. Turn on Files under What it can find, and Command Center above.").helperStyle()
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            ForEach(files.roots) { root in
                FileRootRow(root: root, state: files.isActive ? (files.states[root.id] ?? .notScanned) : .off) { files.removeRoot(id: root.id) }
            }
            HStack {
                Button("Add Folder…") { chooseFolder() }
                    .disabled(files.roots.count >= FileRootRules.limit)
                Button("Look Again Now") { files.refresh(force: true) }
                    .disabled(files.roots.isEmpty || !files.isActive)
                    .help("Reads the file names again")
            }
            if let folderProblem {
                Label {
                    Text(folderProblem).helperStyle()
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
        SettingsFold("Learned order", symbol: "clock.arrow.circlepath", summary: "What you open most comes first") {
            LabeledContent {
                Button("Clear History") { history.clear() }
                    .disabled(history.isEmpty)
            } label: {
                Text(history.isEmpty ? "Nothing learned yet" : count(history.entries.count, "item", none: "") + " remembered")
                Text("Remembers which results you open and how often, never what you type. Stays on this Mac.").helperStyle()
            }
        }
    }

    private func count(_ number: Int, _ noun: String, none: String) -> String {
        number == 0 ? none : number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Search This Folder"
        panel.message = "Command Center will search the names of files inside this folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switch files.addRoot(url.path) {
        case .success: folderProblem = nil
        case .failure(let problem): folderProblem = problem.message
        }
    }
}

private struct QuicklinkRow: View {
    let link: Quicklink
    @ObservedObject var dockModel: DockModel

    private var problem: String? {
        if case .failure(let problem) = QuicklinkTemplate.validate(link.url) { return problem.message }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                SettingsTextField("Quicklink name", text: binding(\.name))
                    .frame(width: 150)
                SettingsTextField("Quicklink URL", text: binding(\.url), kind: .url)
                Button {
                    dockModel.removeQuicklink(id: link.id)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help("Remove")
                .accessibilityLabel("Remove \(link.title)")
            }
            .labelsHidden()
            if let problem {
                Label {
                    Text(problem).helperStyle()
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
    }

    private func binding(_ path: WritableKeyPath<Quicklink, String>) -> Binding<String> {
        Binding(
            get: { link[keyPath: path] },
            set: { value in
                var next = link
                next[keyPath: path] = value
                dockModel.updateQuicklink(next)
            }
        )
    }
}

private struct SnippetRow: View {
    let snippet: Snippet
    @ObservedObject var store: SnippetStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                SettingsTextField("Snippet name", text: binding(\.name))
                TextField("Snippet keyword", text: binding(\.keyword), prompt: Text("Keyword, like ;sig"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                    .help("With Snippet Keywords on, typing this in any app puts the text in its place")
                Button {
                    store.remove(id: snippet.id)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help("Remove")
                .accessibilityLabel("Remove \(snippet.title)")
            }
            SettingsTextArea(label: "Snippet text", text: binding(\.text), hint: "Enter the text to copy", monospaced: true)
                .accessibilityLabel("Snippet text")
            if snippet.isEmpty {
                Label {
                    Text("Add some text to copy.").helperStyle()
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
        .labelsHidden()
    }

    private func binding(_ path: WritableKeyPath<Snippet, String>) -> Binding<String> {
        Binding(
            get: { snippet[keyPath: path] },
            set: { value in
                var next = snippet
                next[keyPath: path] = value
                store.update(next)
            }
        )
    }
}

private struct FileRootRow: View {
    let root: FileRoot
    let state: FileRootState
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(FileEntry.abbreviated(root.path))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(state.text).helperStyle()
            }
            Spacer()
            Button(action: remove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Stop searching this folder")
            .accessibilityLabel("Stop searching \(FileEntry.abbreviated(root.path))")
        }
    }
}

/// Settings > Command Center > Clipboard History: pause, expiry, excluded
/// apps and Clear History. Rows for a fold, under the module's switch.
struct ClipboardSettingsRows: View {
    @ObservedObject var service: ClipboardService
    @State private var confirmClear = false
    @State private var problem: String?

    private static let expiryTitles: [Int: String] = [1: "1 hour", 24: "1 day", 24 * 7: "7 days", 24 * 30: "30 days"]

    var body: some View {
        Group {
            Toggle("Pause for now", isOn: Binding(get: { service.prefs.paused }, set: { service.setPaused($0) }))
                .disabled(!service.isActive)
            Toggle(isOn: Binding(get: { service.prefs.keepsMedia }, set: { service.setKeepsMedia($0) })) {
                Text("Keep images and files too")
                Text("Copied images are kept, encrypted. For copied files only their place on disk is kept.").helperStyle()
            }
            Picker("Keep what I copy for", selection: Binding(get: { service.prefs.expiryHours }, set: { service.setExpiry(hours: $0) })) {
                ForEach(ClipboardPrefs.expiryChoices, id: \.self) { Text(Self.expiryTitles[$0] ?? "\($0) hours").tag($0) }
            }
            ForEach(service.prefs.excludedApps, id: \.self) { bundleID in
                let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                HStack {
                    if let app {
                        Image(nsImage: IconCache.shared.icon(for: app)).resizable().frame(width: 20, height: 20)
                    }
                    Text("Skips \(app.map { FileManager.default.displayName(atPath: $0.path) } ?? bundleID)").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { service.includeApp(bundleID) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Keep text copied in this app again")
                        .accessibilityLabel("Stop skipping \(bundleID)")
                }
            }
            HStack {
                Button("Skip an App…") { chooseApp() }
                Spacer()
                Text(service.isActive ? countText : "").foregroundStyle(.secondary)
                // Also works while the module is off: the encrypted file can outlive it.
                Button("Clear History…") { confirmClear = true }
            }
            if let problem {
                Label {
                    Text(problem).helperStyle()
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            Text("Encrypted on this Mac and never sent anywhere. Password managers and text apps mark as secret are skipped, but Portside can't recognize every secret: pause it or skip an app when that matters. Turning it off keeps what was saved until it expires or you clear it.").helperStyle()
        }
        .confirmationDialog("Clear all clipboard history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { service.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes every saved entry and the encrypted file. It cannot be undone.")
        }
    }

    private var countText: String {
        switch service.entries.count {
        case 0: return "Empty"
        case 1: return "1 entry"
        default: return "\(service.entries.count) entries"
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.prompt = "Skip"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else {
            problem = "That app can't be skipped: it does not identify itself to macOS."
            return
        }
        problem = service.excludeApp(id) ? nil : "That app is already skipped, or the list is full."
    }
}
