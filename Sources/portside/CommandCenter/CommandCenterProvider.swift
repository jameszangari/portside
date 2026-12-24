import AppKit

/// One more place Command Center gets rows from (open windows, calendar
/// events, scripts). `items` reads memory only and must be quick; anything
/// slow starts in `opened` or on a query and calls `changed` when done.
@MainActor
protocol CommandCenterProvider: AnyObject {
    func items(query: String, registry: CommandRegistry) -> [CommandCenterItem]
    /// Whether the rows depend on this query, so typing it needs a fresh
    /// list. Rows that are only filtered by the ranking answer false.
    func answers(_ query: String) -> Bool
    /// The panel opened. `changed` may be called until `closed`.
    func opened(changed: @escaping @MainActor () -> Void)
    func closed()
}

extension CommandCenterProvider {
    func answers(_ query: String) -> Bool { false }
    func opened(changed: @escaping @MainActor () -> Void) {}
    func closed() {}
}

/// Typed prefixes that start a tool: `clip`, `window`, `menu`, `define`.
enum CommandCenterPrefix {
    /// The text after one of `words`, "" for the word alone, nil otherwise.
    static func text(after words: [String], in query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        for word in words {
            guard let range = trimmed.range(of: word, options: [.anchored, .caseInsensitive]) else { continue }
            if range.upperBound == trimmed.endIndex { return "" }
            if trimmed[range.upperBound].isWhitespace {
                return trimmed[range.upperBound...].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}

extension CommandCenterItem {
    /// A row that starts a tool by typing its prefix for you.
    @MainActor static func tool(_ name: String, title: String, symbol: String, keywords: [String], types prefix: String, reason: String?) -> CommandCenterItem {
        var item = CommandCenterItem(
            id: .tool(name), kind: .command, title: title, subtitle: "Command Center", symbolName: symbol, keywords: keywords,
            unavailableReason: reason, invocation: CommandInvocation(command: CommandCenterModule.copyTextCommand),
            primaryTitle: "Open", copyValue: "tool:\(name)", copyTitle: "Copy Result ID"
        )
        item.queryReplacement = prefix + " "
        return item
    }
}

extension CommandRegistry {
    /// Why the command cannot run now, for a row built around it. A command
    /// that is not registered is not in this build.
    func reason(_ id: CommandID) -> String? {
        guard let descriptor = descriptor(for: id) else { return "This build cannot do that." }
        return descriptor.unavailableReason()
    }
}

// MARK: - Toast

/// A short line near the bottom of the screen after the panel closed
/// ("Copied #FF8800"). Never key, ignores the mouse, one at a time.
@MainActor
final class CommandCenterToast {
    static let duration: TimeInterval = 1.4
    private var panel: NSPanel?
    private var hide: DispatchWorkItem?

    func show(_ message: String) {
        guard !message.isEmpty else { return }
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        let width = min(label.intrinsicContentSize.width, 480)
        let size = NSSize(width: width + 32, height: 36)
        let glass = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        glass.material = .hudWindow
        glass.state = .active
        glass.maskImage = Self.mask(height: size.height)
        label.frame = NSRect(x: 16, y: (size.height - label.intrinsicContentSize.height) / 2, width: width, height: label.intrinsicContentSize.height)
        glass.addSubview(label)

        let panel = self.panel ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        self.panel = panel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = CommandCenterPanel.windowLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.animationBehavior = .none
        panel.contentView = glass
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.minY + visible.height * 0.12, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()

        hide?.cancel()
        let work = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration, execute: work)
    }

    private static func mask(height: CGFloat) -> NSImage {
        let radius = height / 2
        let image = NSImage(size: NSSize(width: height + 1, height: height), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
