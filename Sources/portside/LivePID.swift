import AppKit
import Darwin

/// An app's real process ID. After an app updates and relaunches itself
/// (Discord does), macOS can list it with process ID -1 while it runs, and
/// every Accessibility, window or audio lookup by that ID then fails.
extension NSRunningApplication {
    /// `processIdentifier`, or when that is not a real ID, the process running
    /// this app's executable. Still -1 if there is no single match. Any thread.
    var livePID: pid_t {
        let reported = processIdentifier
        // The Dock watchdog runs Portside's executable too, so a search for
        // Portside itself would find two.
        if reported <= 0, self == .current { return getpid() }
        guard reported <= 0, let path = executableURL?.path else { return reported }
        return LivePID.shared.resolve(path: path, launched: launchDate, terminated: isTerminated) ?? reported
    }
}

final class LivePID: @unchecked Sendable {
    static let shared = LivePID()

    private struct Key: Hashable {
        let path: String
        let launched: Date?
    }

    /// How long a failed search is trusted, so callers cannot repeat it in a burst.
    private static let retryAfter: TimeInterval = 5

    private let lock = NSLock()
    private var found: [Key: pid_t] = [:]
    private var missed: [Key: TimeInterval] = [:]
    private let processes: () -> [pid_t]
    private let executable: (pid_t) -> String?
    private let now: () -> TimeInterval

    init(processes: @escaping () -> [pid_t] = LivePID.allProcesses,
         executable: @escaping (pid_t) -> String? = LivePID.executablePath,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.processes = processes
        self.executable = executable
        self.now = now
    }

    func resolve(path: String, launched: Date?, terminated: Bool) -> pid_t? {
        lock.lock()
        defer { lock.unlock() }
        let key = Key(path: path, launched: launched)
        // A quit app keeps the ID it had, so whoever watched it can let go.
        if terminated { return found[key] }
        // The kernel reports real paths, without symlinks.
        let wanted = Self.resolved(path)
        if let pid = found[key], executable(pid) == wanted { return pid }
        if let last = missed[key], now() - last < Self.retryAfter { return found[key] }
        let matches = processes().filter { $0 > 0 && executable($0) == wanted }
        // Two copies of one executable cannot be told apart: no guess.
        guard matches.count == 1 else {
            missed[key] = now()
            return found[key]
        }
        missed[key] = nil
        found[key] = matches[0]
        return matches[0]
    }

    private static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    static func allProcesses() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        // Room for processes that start between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(max(Int(filled), 0)))
    }

    static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
