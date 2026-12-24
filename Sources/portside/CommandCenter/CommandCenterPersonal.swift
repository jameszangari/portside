import Combine
import Foundation
import os.log

/// Where the web search row looks.
enum WebSearchEngine: String, Codable, CaseIterable, Sendable {
    case google, duckDuckGo, bing, kagi, off

    var title: String {
        switch self {
        case .google: return "Google"
        case .duckDuckGo: return "DuckDuckGo"
        case .bing: return "Bing"
        case .kagi: return "Kagi"
        case .off: return "Off"
        }
    }

    /// The search page for `text`, nil when off or empty. Only opened when
    /// the person picks the row; nothing is sent while typing.
    func url(for text: String) -> URL? {
        let base: String
        switch self {
        case .google: base = "https://www.google.com/search"
        case .duckDuckGo: base = "https://duckduckgo.com/"
        case .bing: base = "https://www.bing.com/search"
        case .kagi: base = "https://kagi.com/search"
        case .off: return nil
        }
        guard !text.isEmpty, let value = QuicklinkTemplate.encode(text) else { return nil }
        return URL(string: "\(base)?q=\(value)")
    }
}

/// What the person set about Command Center's results: favorites, short
/// names, global shortcuts, hidden rows, and what Return does with text.
struct CommandCenterPersonal: Codable, Equatable, Sendable {
    static let aliasLimit = 30
    static let favoriteLimit = 30
    static let entryLimit = 200

    /// Result IDs, in order.
    var favorites: [String] = []
    var aliases: [String: String] = [:]
    var hotkeys: [String: HotkeyChord] = [:]
    var hidden: [String] = []
    /// Return pastes a clipboard entry, snippet or emoji into the app you
    /// are in, instead of only copying it. Needs Accessibility.
    var returnPastes = false
    var webSearch = WebSearchEngine.google
    var style = CommandCenterStyle.dock

    init() {}

    /// Lenient: a bad key keeps its default, never the whole file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func known(_ id: String) -> Bool { CommandCenterResultID(rawValue: id) != nil }
        var seen = Set<String>()
        favorites = Array(((try? c.decodeIfPresent([String].self, forKey: .favorites)) ?? []).filter { known($0) && seen.insert($0).inserted }.prefix(Self.favoriteLimit))
        aliases = ((try? c.decodeIfPresent([String: String].self, forKey: .aliases)) ?? [:])
            .filter { known($0.key) }.compactMapValues(Self.cleanAlias)
        hotkeys = ((try? c.decodeIfPresent([String: HotkeyChord].self, forKey: .hotkeys)) ?? [:])
            .filter { known($0.key) && $0.value.isRegisterable }
        hidden = Array(((try? c.decodeIfPresent([String].self, forKey: .hidden)) ?? []).filter(known).prefix(Self.entryLimit))
        returnPastes = (try? c.decodeIfPresent(Bool.self, forKey: .returnPastes)) ?? false
        webSearch = (try? c.decodeIfPresent(WebSearchEngine.self, forKey: .webSearch)) ?? .google
        style = (try? c.decodeIfPresent(CommandCenterStyle.self, forKey: .style)) ?? .dock
    }

    /// Trimmed, one line, bounded; nil when nothing is left.
    static func cleanAlias(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(aliasLimit))
    }

    /// Puts the choices on the built rows and drops hidden ones.
    func applied(to items: [CommandCenterItem]) -> [CommandCenterItem] {
        let order = Dictionary(favorites.enumerated().map { ($1, $0) }) { first, _ in first }
        let hidden = Set(hidden)
        return items.compactMap { item in
            guard !item.kind.isSession else { return item }
            let id = item.id.rawValue
            if hidden.contains(id) { return nil }
            guard order[id] != nil || aliases[id] != nil || hotkeys[id] != nil else { return item }
            var item = item
            item.favoriteOrder = order[id]
            item.alias = aliases[id]
            item.hotkey = hotkeys[id]?.displayString
            return item
        }
    }
}

/// `CommandCenterPersonal` on this Mac, in `command-center-personal.json`
/// next to dock.json, mode 0600.
@MainActor
final class CommandCenterPersonalStore: ObservableObject {
    static let shared = CommandCenterPersonalStore(url: CommandCenterPersonalStore.defaultURL)

    @Published private(set) var value = CommandCenterPersonal()
    /// Runs after any change (Command Center re-reads its rows).
    var onChange: (@MainActor () -> Void)?

    private let url: URL?
    private let logger = Logger(subsystem: "com.james.portside", category: "CommandCenter")

    /// `url` nil keeps the choices in memory only (tests).
    init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode(CommandCenterPersonal.self, from: data) { value = saved }
    }

    nonisolated static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("com.james.portside").appendingPathComponent("command-center-personal.json")
    }

    /// Adds or removes a favorite. Returns whether it is one now.
    @discardableResult
    func toggleFavorite(_ id: CommandCenterResultID) -> Bool {
        var next = value
        if let index = next.favorites.firstIndex(of: id.rawValue) {
            next.favorites.remove(at: index)
        } else if next.favorites.count < CommandCenterPersonal.favoriteLimit {
            next.favorites.append(id.rawValue)
        }
        update(next)
        return value.favorites.contains(id.rawValue)
    }

    /// Moves a favorite one place. Out of range does nothing.
    func moveFavorite(_ id: CommandCenterResultID, by step: Int) {
        guard let index = value.favorites.firstIndex(of: id.rawValue), value.favorites.indices.contains(index + step) else { return }
        var next = value
        next.favorites.swapAt(index, index + step)
        update(next)
    }

    func setAlias(_ alias: String, for id: CommandCenterResultID) {
        var next = value
        next.aliases[id.rawValue] = CommandCenterPersonal.cleanAlias(alias)
        update(next)
    }

    func setHotkey(_ chord: HotkeyChord?, for id: CommandCenterResultID) {
        var next = value
        next.hotkeys[id.rawValue] = chord.flatMap { $0.isRegisterable ? $0 : nil }
        update(next)
    }

    func setHidden(_ hidden: Bool, for id: CommandCenterResultID) {
        var next = value
        next.hidden.removeAll { $0 == id.rawValue }
        if hidden { next.hidden.append(id.rawValue) }
        update(next)
    }

    func setReturnPastes(_ on: Bool) {
        var next = value
        next.returnPastes = on
        update(next)
    }

    func setWebSearch(_ engine: WebSearchEngine) {
        var next = value
        next.webSearch = engine
        update(next)
    }

    func setStyle(_ style: CommandCenterStyle) {
        var next = value
        next.style = style
        update(next)
    }

    private func update(_ next: CommandCenterPersonal) {
        guard next != value else { return }
        value = next
        save()
        onChange?()
    }

    private func save() {
        guard let url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(value).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            logger.error("command center choices not saved: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// The global shortcuts given to single results. Re-registered as a set when
/// one changes; nothing is registered while Command Center is off.
@MainActor
final class CommandCenterItemHotkeys {
    private var registered: [String: (chord: HotkeyChord, token: AnyObject)] = [:]
    private let registrar: CommandCenterHotkey.Registrar
    private let onPress: (CommandCenterResultID) -> Void
    /// Result IDs whose shortcut macOS refused.
    private(set) var refused: Set<String> = []

    init(registrar: @escaping CommandCenterHotkey.Registrar, onPress: @escaping (CommandCenterResultID) -> Void) {
        self.registrar = registrar
        self.onPress = onPress
    }

    func update(_ chords: [String: HotkeyChord]) {
        // Release first, so a chord can move from one result to another.
        for (id, entry) in registered where chords[id] != entry.chord { registered[id] = nil }
        refused = []
        for (raw, chord) in chords.sorted(by: { $0.key < $1.key }) where registered[raw] == nil {
            guard let id = CommandCenterResultID(rawValue: raw) else { continue }
            if let token = registrar(chord, { [onPress] in onPress(id) }) {
                registered[raw] = (chord, token)
            } else {
                refused.insert(raw)
            }
        }
    }
}
