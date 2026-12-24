import AppKit

/// The regular (Dock-visible) running apps, for code that asks every second
/// or two. Any thread.
///
/// `activationPolicy` is a LaunchServices round trip per app, and was most of
/// the cost of the badge and activity timers. AppKit hands out new
/// `NSRunningApplication` instances on each read, all with the same hash, so
/// answers cannot be kept per app; the finished list is kept instead.
enum DockVisibleApps {
    private static let list = KeptList<NSRunningApplication>(
        read: { NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular } },
        now: { ProcessInfo.processInfo.systemUptime }
    )

    static func current() -> [NSRunningApplication] {
        list.current().filter { !$0.isTerminated }
    }

    /// Call when an app launched or quit, before asking again.
    static func appsChanged() { list.invalidate() }
}

/// A list that is slow to read, kept for a while or until invalidated.
final class KeptList<Element>: @unchecked Sendable {
    /// An app that adds or drops its Dock icon while running (a menu bar app
    /// opening its Settings) sends no notice, and shows up within this long.
    static var keep: TimeInterval { 10 }
    /// Apps often settle their policy just after launching, so the list is
    /// kept only briefly for a while after a change.
    static var settling: TimeInterval { 10 }
    static var keepWhileSettling: TimeInterval { 1.5 }

    private let lock = NSLock()
    private var kept: (list: [Element], readAt: TimeInterval)?
    private var changedAt: TimeInterval?
    private var generation = 0
    private let read: () -> [Element]
    private let now: () -> TimeInterval

    init(read: @escaping () -> [Element], now: @escaping () -> TimeInterval) {
        self.read = read
        self.now = now
    }

    func current() -> [Element] {
        let time = now()
        lock.lock()
        let settling = changedAt.map { time - $0 < Self.settling } ?? false
        if let kept, time - kept.readAt < (settling ? Self.keepWhileSettling : Self.keep) {
            lock.unlock()
            return kept.list
        }
        let started = generation
        lock.unlock()
        // Not under the lock: `invalidate` runs on the main thread.
        let list = read()
        lock.lock()
        defer { lock.unlock() }
        // Changed during the read: right for this caller, not worth keeping.
        if generation == started { kept = (list, time) }
        return list
    }

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        kept = nil
        changedAt = now()
        generation += 1
    }
}
