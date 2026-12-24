import Foundation

/// Stable identifier of one Command Center result, unique across providers:
/// `command:<CommandID>`, `app:<bundle id, lowercased>` (`app:<path>` for an
/// app without one), `settings:<pane>`, `quicklink:<uuid, lowercased>`, `snippet:<uuid, lowercased>`, `shortcut:<uuid, lowercased>`, `file:<path>`,
/// `server:<port>-<pid>-<start>` (see `LocalServer.key`), `lookup:port`,
/// `calc:result`, `emoji:<hex>`.
/// Selection, the Action Panel, screens and history all key on it. Server
/// and lookup IDs live for one session and are never written to history.
struct CommandCenterResultID: Hashable, Comparable, Sendable, CustomStringConvertible {
    let rawValue: String

    private init(unchecked rawValue: String) { self.rawValue = rawValue }

    /// Read back from a saved file: only results that outlive one session.
    init?(rawValue: String) {
        let prefixes = ["command:", "app:", "settings:", "quicklink:", "snippet:", "shortcut:", "script:", "pane:", "tool:"]
        guard let prefix = prefixes.first(where: rawValue.hasPrefix), rawValue.count > prefix.count else { return nil }
        self.rawValue = rawValue
    }

    static func command(_ id: CommandID) -> Self { Self(unchecked: "command:\(id.rawValue)") }

    static func application(bundleIdentifier: String?, path: String) -> Self {
        if let bundleIdentifier, !bundleIdentifier.isEmpty { return Self(unchecked: "app:\(bundleIdentifier.lowercased())") }
        return Self(unchecked: "app:\(path)")
    }

    static func settings(_ pane: String) -> Self { Self(unchecked: "settings:\(pane)") }

    static func quicklink(_ id: UUID) -> Self { Self(unchecked: "quicklink:\(id.uuidString.lowercased())") }

    static func snippet(_ id: UUID) -> Self { Self(unchecked: "snippet:\(id.uuidString.lowercased())") }

    /// `menubar:<item key>`, session only.
    static func menuBarItem(_ key: String) -> Self { Self(unchecked: "menubar:\(key)") }

    static func shortcut(_ id: UUID) -> Self { Self(unchecked: "shortcut:\(id.uuidString.lowercased())") }

    /// `file:<absolute path>`, session only (never written to history).
    static func file(_ path: String) -> Self { Self(unchecked: "file:\(path)") }

    /// `clip:<uuid>`, session only (copied text never reaches history).
    static func clipboard(_ id: UUID) -> Self { Self(unchecked: "clip:\(id.uuidString.lowercased())") }

    /// `script:<path>` of a script command.
    static func script(_ path: String) -> Self { Self(unchecked: "script:\(path)") }

    /// `pane:<id>` of a macOS System Settings pane.
    static func systemPane(_ id: String) -> Self { Self(unchecked: "pane:\(id)") }

    /// `tool:<name>`: a row that starts a tool ("Clipboard History" types `clip`).
    static func tool(_ name: String) -> Self { Self(unchecked: "tool:\(name)") }

    /// Rows a provider makes for one session (`window:3`, `event:…`, `menu:…`).
    static func session(_ kind: String, _ key: String) -> Self { Self(unchecked: "\(kind):\(key)") }

    static func server(_ key: String) -> Self { Self(unchecked: "server:\(key)") }

    static let portLookup = Self(unchecked: "lookup:port")

    /// The calculator's row for the current query. Session only.
    static let calculation = Self(unchecked: "calc:result")

    /// `emoji:<code point in hex>`, session only.
    static func emoji(_ scalars: String) -> Self { Self(unchecked: "emoji:\(scalars)") }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var description: String { rawValue }
}

/// What Return runs: one registry command and its input. Every result kind
/// goes through `CommandRegistry.execute`; there is no second executor.
struct CommandInvocation: Equatable, Sendable {
    let command: CommandID
    var input: CommandInput = .none
    /// Success keeps the panel open (a refresh that updates its rows).
    var staysOpen = false
    /// Asked before running; Return again runs it. nil runs right away.
    var confirmation: String?
    /// Success shows the row's details (a script's output).
    var opensDetails = false
}

/// A query plus the generation it belongs to. Results from an older
/// generation are dropped by the state machine.
struct CommandCenterSearchRequest: Equatable, Sendable {
    let generation: Int
    let query: String
    /// A catalog refresh re-ran the same query: keep the selected row.
    var preservesSelection = false
}

/// The groups of the empty query, in order.
enum CommandCenterSection: Int {
    case upNext, favorites, suggestions, commands

    static func of(_ item: CommandCenterItem) -> CommandCenterSection {
        if item.kind == .event { return .upNext }
        if item.favoriteOrder != nil { return .favorites }
        return item.usage > 0 ? .suggestions : .commands
    }

    var title: String {
        switch self {
        case .upNext: return "Up next"
        case .favorites: return "Favorites"
        case .suggestions: return "Suggestions"
        case .commands: return "Commands"
        }
    }
}

// MARK: - Ranking

/// Deterministic ranking. Match tier first, then frecency, then title, then
/// result ID, so equal input always gives the same order.
enum CommandCenterRanker {
    /// Lower is better.
    enum Tier: Int, Comparable {
        /// The item answers exactly this query (a port lookup and its servers).
        case answer
        /// The whole title equals the query.
        case exact
        /// The title starts with the query.
        case titlePrefix
        /// Every query word starts a word of the title.
        case titleWords
        /// Every query word starts a word of the title or a keyword.
        case keywords
        /// The query starts the title's initials ("vsc" for Visual Studio Code).
        case initials
        /// The query's letters appear in order in the title.
        case fuzzy
        /// Always offered last for any query ("Search the web for …").
        case fallback

        static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    struct Match: Equatable {
        let tier: Tier
        /// Fuzzy: how spread out the letters are, lower is tighter. Answer:
        /// server cards and quick answers (their own order, 0 first) before
        /// the lookup row (1).
        var spread = 0
    }

    /// Fuzzy and initials matching need at least this many letters, so one
    /// or two keystrokes do not match nearly everything.
    static let fuzzyMinimum = 3

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func words(_ text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func terms(_ query: String) -> [String] {
        words(normalize(query))
    }

    /// The query as an answer key: its terms, space separated, so case,
    /// accents and punctuation do not start a new lookup.
    static func answerKey(_ query: String) -> String {
        terms(query).joined(separator: " ")
    }

    static func match(_ item: CommandCenterItem, terms: [String], query: String = "") -> Match? {
        guard !terms.isEmpty else { return Match(tier: .exact) }
        if item.isFallback { return Match(tier: .fallback, spread: item.answerOrder) }
        if let answer = item.answers, answer == terms.joined(separator: " ") {
            return Match(tier: .answer, spread: item.kind == .lookup ? 1 : item.answerOrder)
        }
        let title = normalize(item.title)
        let titleWords = words(title)
        let joined = terms.joined(separator: " ")
        if let alias = item.alias, !alias.isEmpty {
            // An alias is a choice the person made, so it beats a title.
            let words = words(normalize(alias)).joined(separator: " ")
            if words == joined { return Match(tier: .exact, spread: -1) }
            if words.hasPrefix(joined) { return Match(tier: .titlePrefix) }
        }
        if item.argumentText(in: query) != nil { return Match(tier: .titlePrefix) }
        if titleWords.joined(separator: " ") == joined { return Match(tier: .exact) }
        if titleWords.joined(separator: " ").hasPrefix(joined) { return Match(tier: .titlePrefix) }
        if terms.allSatisfy({ term in titleWords.contains { $0.hasPrefix(term) } }) { return Match(tier: .titleWords) }
        let keywordWords = item.keywords.flatMap { words(normalize($0)) }
        if terms.allSatisfy({ term in titleWords.contains { $0.hasPrefix(term) } || keywordWords.contains { $0.hasPrefix(term) } }) {
            return Match(tier: .keywords)
        }
        if item.matchesServerQueries, LocalServerText.isServerQuery(terms) { return Match(tier: .keywords) }
        // Initials and fuzzy take one word only: "vsc", not "v sc".
        guard terms.count == 1, let term = terms.first, term.count >= fuzzyMinimum else { return nil }
        if String(titleWords.compactMap(\.first)).hasPrefix(term) {
            return Match(tier: .initials)
        }
        if let spread = subsequenceSpread(of: term, in: titleWords.joined()) {
            return Match(tier: .fuzzy, spread: spread)
        }
        return nil
    }

    /// Characters between the first and last matched letter, greedy from
    /// the left. Nil when `needle` is not a subsequence.
    static func subsequenceSpread(of needle: String, in haystack: String) -> Int? {
        var remaining = needle[...]
        var first: Int?
        var last = 0
        for (index, character) in haystack.enumerated() {
            guard let next = remaining.first else { break }
            if character == next {
                if first == nil { first = index }
                last = index
                remaining = remaining.dropFirst()
            }
        }
        guard remaining.isEmpty, let first else { return nil }
        return last - first + 1 - needle.count
    }

    /// The ranked IDs for `query`, or nil when `isCancelled` turned true
    /// part way (checked every 64 items). An empty query is the default list.
    static func rank(
        _ items: [CommandCenterItem],
        query: String,
        isCancelled: () -> Bool = { false }
    ) -> [CommandCenterResultID]? {
        let terms = terms(query)
        if terms.isEmpty { return defaultOrder(items).map(\.id) }
        var scored: [(match: Match, item: CommandCenterItem)] = []
        for (index, item) in items.enumerated() {
            if index % 64 == 0, isCancelled() { return nil }
            if let match = match(item, terms: terms, query: query) { scored.append((match, item)) }
        }
        if isCancelled() { return nil }
        // "5 mi in km" holds a number, but it asked for the answer it got.
        if scored.contains(where: { $0.match.tier == .answer && $0.item.kind.isQuickAnswer }) {
            scored.removeAll { $0.item.matchesServerQueries && $0.match.tier == .keywords }
        }
        scored.sort { lhs, rhs in
            if lhs.match.tier != rhs.match.tier { return lhs.match.tier < rhs.match.tier }
            if lhs.match.spread != rhs.match.spread { return lhs.match.spread < rhs.match.spread }
            return precedes(lhs.item, rhs.item)
        }
        return scored.map(\.item.id)
    }

    /// Empty query: used results by frecency, then every result that is not
    /// an app (commands, Settings, quicklinks) by title. Shortcuts and
    /// snippets wait for a typed query. Apps appear once
    /// typed or used, so the first screen is not a list of every app.
    static func defaultOrder(_ items: [CommandCenterItem]) -> [CommandCenterItem] {
        items.filter { item in
            if item.isFallback { return false }
            if item.kind == .event { return item.showsUnprompted }
            if item.favoriteOrder != nil { return true }
            return !item.kind.requiresQuery && (item.usage > 0 || !item.kind.waitsForUse)
        }.sorted { lhs, rhs in
            let left = CommandCenterSection.of(lhs), right = CommandCenterSection.of(rhs)
            if left != right { return left.rawValue < right.rawValue }
            if let first = lhs.favoriteOrder, let second = rhs.favoriteOrder, first != second { return first < second }
            if left == .upNext { return lhs.answerOrder < rhs.answerOrder }
            let leftUsed = lhs.usage > 0, rightUsed = rhs.usage > 0
            if leftUsed != rightUsed { return leftUsed }
            return precedes(lhs, rhs)
        }
    }

    /// Frecency, then case-insensitive title, then ID: never hash or input order.
    static func precedes(_ lhs: CommandCenterItem, _ rhs: CommandCenterItem) -> Bool {
        if lhs.usage != rhs.usage { return lhs.usage > rhs.usage }
        let left = lhs.title.lowercased(), right = rhs.title.lowercased()
        if left != right { return left < right }
        return lhs.id < rhs.id
    }
}

// MARK: - Searcher

/// Runs one ranking at a time off the main thread. Starting a search
/// cancels the one in flight; a canceled search never delivers, and the
/// state machine also drops any result whose generation is not the latest.
@MainActor
final class CommandCenterSearcher {
    private var task: Task<Void, Never>?

    func start(
        _ request: CommandCenterSearchRequest,
        items: [CommandCenterItem],
        deliver: @escaping @MainActor (CommandCenterSearchRequest, [CommandCenterResultID]) -> Void
    ) {
        task?.cancel()
        task = Task.detached(priority: .userInitiated) {
            guard let ranked = CommandCenterRanker.rank(items, query: request.query, isCancelled: { Task.isCancelled }) else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                deliver(request, ranked)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
