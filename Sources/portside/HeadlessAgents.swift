import AppKit
import Darwin
import Foundation

/// Claude Code and Codex runs that an app starts as a one-shot subprocess
/// (`claude -p`, `codex exec`), such as Crate's song ideas. Those apps often
/// turn off the user's settings, so no Portside hook fires. Each run is one
/// process with no terminal: working while it lives, done once it exits.
enum HeadlessAgents {
    struct Run: Equatable {
        let pid: pid_t
        let provider: String
        let started: Date
        let project: String?
        let hostName: String?
        let hostBundleID: String?
    }

    /// "claude" or "codex" for a one-shot run's command line, else nil.
    /// Interactive sessions, `codex app-server` and the like stay out: a
    /// process that idles between turns would read as working.
    static func provider(arguments: [String], hasTerminal: Bool) -> String? {
        guard !hasTerminal, let first = arguments.first else { return nil }
        let rest = arguments.dropFirst()
        switch (first as NSString).lastPathComponent {
        case "claude":
            return rest.contains("-p") || rest.contains("--print") ? "claude" : nil
        case "codex":
            return rest.first { !$0.hasPrefix("-") } == "exec" ? "codex" : nil
        default:
            return nil
        }
    }

    /// The working folder's name, unless it is a scratch folder an app made
    /// for the run (under Library or a temporary folder) or the home folder.
    static func project(cwd: String?, home: String) -> String? {
        guard let cwd, !cwd.isEmpty, cwd != "/" else { return nil }
        let path = (cwd as NSString).standardizingPath
        let home = (home as NSString).standardizingPath
        if path == home || path.hasPrefix(home + "/Library/") || path.hasPrefix("/private/var/") || path.hasPrefix("/var/")
            || path.hasPrefix("/tmp/") || path.hasPrefix("/private/tmp/") {
            return nil
        }
        return (path as NSString).lastPathComponent
    }

    /// Remembers runs so a finished one shows as done for a while.
    final class Tracker {
        static let shared = Tracker()
        static let keepDone: TimeInterval = 30 * 60

        private var live: [pid_t: Run] = [:]
        private var finished: [(run: Run, ended: Date)] = []

        /// `runs` are the ones alive now. Sessions are newest first.
        func update(_ runs: [Run], now: Date = Date()) -> [AgentSession] {
            let current = Dictionary(runs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
            for (pid, run) in live where current[pid]?.started != run.started {
                finished.append((run, now))
            }
            live = current
            finished.removeAll { now.timeIntervalSince($0.ended) > Self.keepDone }
            let working = runs.map { session($0, state: .running, updated: $0.started) }
            let done = finished.map { session($0.run, state: .done, updated: $0.ended) }
            return (working + done).sorted { $0.updated > $1.updated }
        }

        private func session(_ run: Run, state: AgentState, updated: Date) -> AgentSession {
            AgentSession(
                id: "headless:\(run.provider):\(run.pid):\(Int(run.started.timeIntervalSince1970))",
                provider: AgentProvider.named(run.provider),
                pid: state == .running ? run.pid : 0,
                state: state,
                needsAttention: false,
                ended: false,
                updated: updated,
                project: run.project,
                host: run.hostName,
                focusBundleIDs: run.hostBundleID.map { [$0] } ?? []
            )
        }
    }

    /// Live one-shot runs hosted by an app. `skipping` are pids already
    /// reported by a hook; `skipHosts` are apps read another way (T3 Code).
    static func scan(skipping: Set<pid_t>, skipHosts: Set<String>) -> [Run] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var runs: [Run] = []
        for pid in allPIDs() where !skipping.contains(pid) {
            guard let path = executablePath(pid) else { continue }
            let name = (path as NSString).lastPathComponent
            guard name == "claude" || name == "codex", let info = processInfo(pid) else { continue }
            let arguments = Self.arguments(pid) ?? []
            guard let provider = provider(arguments: [path] + arguments.dropFirst(), hasTerminal: info.kp_eproc.e_tdev != -1),
                  let host = AgentFocus.hostApp(of: pid) else { continue }
            if let id = host.bundleIdentifier, skipHosts.contains(id) { continue }
            let start = info.kp_proc.p_starttime
            runs.append(Run(
                pid: pid, provider: provider,
                started: Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000),
                project: project(cwd: cwd(pid), home: home),
                hostName: host.localizedName, hostBundleID: host.bundleIdentifier
            ))
        }
        return runs
    }

    // MARK: - Processes

    private static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return [] }
        return pids.prefix(Int(filled)).filter { $0 > 0 }
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func processInfo(_ pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var length = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &length, nil, 0) == 0, length > 0 else { return nil }
        return info
    }

    /// argv from `KERN_PROCARGS2`: argc, the executable path, padding, argv.
    private static func arguments(_ pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var result: [String] = []
        while index < size, result.count < argc {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            result.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return result
    }

    private static func cwd(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
    }
}
