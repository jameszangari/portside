import AppKit
import Carbon.HIToolbox

/// The end of what was just typed, kept in memory only to spot a keyword.
struct KeywordBuffer: Equatable {
    static let limit = Snippet.keywordLimit + 1
    private(set) var text = ""

    mutating func type(_ characters: String) { text = String((text + characters).suffix(Self.limit)) }
    mutating func deleteBackward() { if !text.isEmpty { text.removeLast() } }
    mutating func clear() { text = "" }

    /// The longest keyword that was just finished. One that starts with a
    /// letter must start a word, so "sig" is not found in "design".
    func match(_ keywords: [String]) -> String? {
        keywords.filter { keyword in
            guard keyword.count >= Snippet.keywordMinimum, text.hasSuffix(keyword) else { return false }
            guard let first = keyword.first, first.isLetter || first.isNumber, let before = text.dropLast(keyword.count).last else { return true }
            return !before.isLetter && !before.isNumber
        }.max { $0.count < $1.count }
    }
}

/// Replaces a typed snippet keyword with its text, in any app. Listens (never
/// blocks) through a global key monitor while the module runs; keeps at most
/// the last 31 characters, in memory, and forgets them on a click, an app
/// switch, a cursor key or a password field.
@MainActor
final class SnippetKeywordExpander {
    private let snippets: @MainActor () -> [Snippet]
    private var buffer = KeywordBuffer()
    private var monitors: [Any] = []
    private var observer: NSObjectProtocol?

    init(snippets: @escaping @MainActor () -> [Snippet]) { self.snippets = snippets }

    func start() {
        guard monitors.isEmpty else { return }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in MainActor.assumeIsolated { self?.keyDown(event) } },
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in MainActor.assumeIsolated { self?.buffer.clear() } },
        ].compactMap { $0 }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.buffer.clear() }
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        buffer.clear()
    }

    private func keyDown(_ event: NSEvent) {
        // Portside's own backspaces and ⌘V.
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == PasteService.marker { return }
        guard !IsSecureEventInputEnabled(), event.modifierFlags.intersection([.command, .control]).isEmpty else { return buffer.clear() }
        if Int(event.keyCode) == kVK_Delete { return buffer.deleteBackward() }
        guard let characters = event.characters, !characters.isEmpty,
              characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) else { return buffer.clear() }
        buffer.type(characters)
        let known = snippets().filter { !$0.isEmpty }
        guard let keyword = buffer.match(known.map(\.keyword)), let snippet = known.first(where: { $0.keyword == keyword }) else { return }
        buffer.clear()
        expand(snippet, typed: keyword.count)
    }

    private func expand(_ snippet: Snippet, typed count: Int) {
        let board = NSPasteboard.general
        let text = SnippetTemplate.fill(snippet.text, clipboard: board.string(forType: .string))
        // What was copied goes back afterwards.
        let saved = (board.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        for _ in 0..<count { PasteService.press(CGKeyCode(kVK_Delete)) }
        board.clearContents()
        board.setString(text, forType: .string)
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let mine = board.changeCount
        ClipboardService.shared.noteOwnWrite(changeCount: mine)
        PasteService.pasteSoon {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                // Something newer was copied meanwhile: leave it.
                guard board.changeCount == mine else { return }
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
                MainActor.assumeIsolated { ClipboardService.shared.noteOwnWrite(changeCount: board.changeCount) }
            }
        }
    }
}

/// The optional `snippetKeywords` module. Off by default and held off by
/// restricted mode: it listens to typing.
@MainActor
final class SnippetKeywordsModule: PortsideModule {
    static let moduleID = ModuleID("snippetKeywords")!

    let id = SnippetKeywordsModule.moduleID
    let title = "Snippet Keywords"
    let summary = "Type a snippet's keyword in any app and its text replaces it."
    let fallback = "Snippets can still be copied or pasted from Command Center."
    let dependencies: [ModuleDependency] = [.module(CommandCenterModule.moduleID), .permission(.accessibility)]
    private let expander: SnippetKeywordExpander

    init(expander: SnippetKeywordExpander) { self.expander = expander }

    func start(_ context: ModuleContext) throws {
        expander.start()
        context.onStop { [expander] in MainActor.assumeIsolated { expander.stop() } }
    }
}
