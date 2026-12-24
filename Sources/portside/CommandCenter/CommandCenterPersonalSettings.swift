import AppKit
import SwiftUI

/// Settings > Command Center: favorites, short names, shortcuts and hidden
/// results. What is already set is listed; the search finds more to set.
struct CommandCenterPersonalRows: View {
    @ObservedObject var store: CommandCenterPersonalStore
    @ObservedObject private var status = CommandCenterStatus.shared
    /// Names a Portside shortcut that already uses these keys, or nil.
    let conflict: (HotkeyChord) -> String?
    @State private var items: [CommandCenterItem] = []

    private static let foundLimit = 6

    private var byID: [String: CommandCenterItem] {
        Dictionary(items.map { ($0.id.rawValue, $0) }) { first, _ in first }
    }

    /// Favorites in their order, then the rest that has a name or shortcut.
    private var customized: [String] {
        let value = store.value
        let others = Set(value.aliases.keys).union(value.hotkeys.keys).subtracting(value.favorites)
        let known = byID
        return value.favorites + others.sorted { (known[$0]?.title ?? $0) < (known[$1]?.title ?? $1) }
    }

    private var found: [CommandCenterItem] {
        let terms = CommandCenterRanker.terms(status.customizeQuery)
        guard !terms.isEmpty else { return [] }
        let shown = Set(customized)
        let matches = items.filter { item in
            let words = CommandCenterRanker.words(CommandCenterRanker.normalize(item.title))
            return !shown.contains(item.id.rawValue) && terms.allSatisfy { term in words.contains { $0.hasPrefix(term) } }
        }
        return Array(matches.sorted { ($0.title.count, $0.title) < ($1.title.count, $1.title) }.prefix(Self.foundLimit))
    }

    var body: some View {
        Text("Star what you use most to keep it at the top. Give anything a short name to type, or keys that run it from any app.").helperStyle()
        TextField("Find an app or command to set up", text: $status.customizeQuery, prompt: Text("Find an app or command to set up"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .onChange(of: status.catalogVersion, initial: true) { items = status.catalog() }
        let known = byID, listed = customized
        ForEach(found) { row(id: $0.id, item: $0) }
        if !CommandCenterRanker.terms(status.customizeQuery).isEmpty, found.isEmpty,
           !listed.contains(where: { known[$0]?.title.localizedCaseInsensitiveContains(status.customizeQuery) == true }) {
            Text("Nothing by that name.").helperStyle()
        }
        ForEach(listed, id: \.self) { raw in
            if let id = CommandCenterResultID(rawValue: raw) { row(id: id, item: known[raw]) }
        }
        if !store.value.hidden.isEmpty {
            ForEach(store.value.hidden, id: \.self) { raw in
                if let id = CommandCenterResultID(rawValue: raw) {
                    HStack {
                        Image(systemName: "eye.slash").foregroundStyle(.secondary).frame(width: 20)
                        Text("\(known[raw]?.title ?? "An item no longer here") is hidden")
                        Spacer()
                        Button("Show Again") { store.setHidden(false, for: id) }
                    }
                }
            }
        }
    }

    private func row(id: CommandCenterResultID, item: CommandCenterItem?) -> some View {
        CommandCenterPersonalRow(id: id, item: item, store: store, refused: status.refusedHotkeys.contains(id.rawValue)) { chord in
            if let owner = conflict(chord) { return "Already Portside's \(owner) shortcut." }
            if let other = store.value.hotkeys.first(where: { $0.value == chord && $0.key != id.rawValue }) {
                return "Already used by \(byID[other.key]?.title ?? "another item")."
            }
            return HotkeyConflicts.conflict(for: chord, system: HotkeyConflicts.systemHotkeys(), portside: []) == nil ? nil : "macOS already uses these keys."
        }
    }
}

private struct CommandCenterPersonalRow: View {
    let id: CommandCenterResultID
    /// nil when the app or link is gone; its settings can still be cleared.
    let item: CommandCenterItem?
    @ObservedObject var store: CommandCenterPersonalStore
    let refused: Bool
    let refusal: (HotkeyChord) -> String?
    /// Held here so a space can be typed before the next word.
    @State private var alias = ""

    private var title: String { item?.title ?? "No longer here" }
    private var isFavorite: Bool { store.value.favorites.contains(id.rawValue) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                icon
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    Text(item?.subtitle ?? "Removed app, link or script").helperStyle()
                }
                Spacer()
                if isFavorite {
                    move(-1, "chevron.up", "Move up")
                    move(1, "chevron.down", "Move down")
                }
                Button { store.toggleFavorite(id) } label: {
                    Image(systemName: isFavorite ? "star.fill" : "star").foregroundStyle(isFavorite ? Color.yellow : Color.secondary)
                }
                .help(isFavorite ? "Remove from favorites" : "Keep at the top")
                .accessibilityLabel(isFavorite ? "Remove \(title) from favorites" : "Add \(title) to favorites")
            }
            .buttonStyle(.borderless)
            HStack(spacing: 12) {
                TextField("Short name for \(title)", text: $alias, prompt: Text("Short name"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .onChange(of: alias) { _, text in store.setAlias(text, for: id) }
                HotkeyRecorderButton(title: "Shortcut", chord: store.value.hotkeys[id.rawValue], defaultChord: nil, refusal: refusal) { store.setHotkey($0, for: id) }
            }
            .padding(.leading, 28)
            if refused {
                Text("macOS refused these keys. Another app may use them.").helperStyle().padding(.leading, 28)
            }
        }
        .onAppear { alias = store.value.aliases[id.rawValue] ?? "" }
    }

    @ViewBuilder private var icon: some View {
        if let path = item?.iconPath {
            Image(nsImage: CommandCenterIconCache.icon(for: path)).resizable().frame(width: 20, height: 20)
        } else {
            Image(systemName: item?.symbolName ?? "questionmark").foregroundStyle(.secondary).frame(width: 20)
        }
    }

    private func move(_ step: Int, _ symbol: String, _ label: String) -> some View {
        Button { store.moveFavorite(id, by: step) } label: { Image(systemName: symbol) }
            .help(label)
            .accessibilityLabel("\(label): \(title)")
    }
}

/// What Return does with text, and where web searches go.
struct CommandCenterReturnRows: View {
    @ObservedObject var store: CommandCenterPersonalStore

    var body: some View {
        Toggle(isOn: Binding(get: { store.value.returnPastes }, set: { store.setReturnPastes($0) })) {
            Text("Paste with Return")
            Text("Return puts a clipboard entry, snippet or emoji straight into the app you are in. Off, it copies and you paste. Needs Accessibility.").helperStyle()
        }
        if store.value.returnPastes, let reason = PasteService.unavailableReason {
            Label {
                Text(reason).helperStyle()
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        Picker(selection: Binding(get: { store.value.webSearch }, set: { store.setWebSearch($0) })) {
            ForEach(WebSearchEngine.allCases, id: \.self) { Text($0.title).tag($0) }
        } label: {
            Text("Search the web with")
            Text("Listed last for anything you type. Nothing is sent until you pick it.").helperStyle()
        }
    }
}

/// The folder scripts are read from and what was found in it.
struct ScriptCommandsRows: View {
    @ObservedObject var service: ScriptCommandsService

    var body: some View {
        Text("Put scripts in one folder and run them by name. Each needs a line such as `# @raycast.title Clean Downloads` near the top. Only add scripts you trust: they can do anything you can.").helperStyle()
        HStack {
            if let folder = service.folder {
                VStack(alignment: .leading, spacing: 2) {
                    Text(FileEntry.abbreviated(folder)).lineLimit(1).truncationMode(.middle)
                    Text(service.isActive ? (service.scripts.isEmpty ? "No scripts found yet" : service.scripts.count == 1 ? "1 script" : "\(service.scripts.count) scripts")
                         : "Turn on Script Commands to use them").helperStyle()
                }
                Spacer()
                Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }
                Button("Forget") { service.setFolder(nil) }.help("Stops using this folder. Nothing in it is deleted.")
            } else {
                Text("No folder chosen").foregroundStyle(.secondary)
                Spacer()
            }
            Button(service.folder == nil ? "Choose Folder…" : "Change…") { choose() }
        }
        .onAppear { service.refresh() }
        ForEach(service.scripts, id: \.path) { script in
            HStack(spacing: 8) {
                if let emoji = script.emoji { Text(emoji).frame(width: 20) } else { Image(systemName: "terminal").foregroundStyle(.secondary).frame(width: 20) }
                Text(script.title).lineLimit(1)
                Spacer()
                if !script.isExecutable { Text("Not executable").foregroundStyle(.orange) }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use This Folder"
        panel.message = "Choose the folder that holds your scripts."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        service.setFolder(url.path)
    }
}

/// Every layout as a small picture, so the names need no explaining.
struct WindowLayoutsGuide: View {
    private static let shown = WindowPlacement.allCases

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Type a name, such as left half. To give one its own keys, find it under Favorites, aliases and shortcuts.").helperStyle()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(Self.shown, id: \.self) { placement in
                    Label { Text(placement.title).font(.system(size: 12)) } icon: { Image(systemName: placement.symbol).foregroundStyle(.secondary) }
                }
            }
        }
    }
}
