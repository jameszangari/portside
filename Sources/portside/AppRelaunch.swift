import AppKit
import os.log

/// Quits an app and opens it again once it is gone (Command or, for Finder,
/// Option on the tile menu). Event driven: KVO on `isTerminated`.
final class AppRelaunch {
    static let finderID = "com.apple.finder"

    private static let logger = Logger(subsystem: "com.james.portside", category: "AppRelaunch")
    /// An app that stays open (unsaved changes, Cancel) is left alone after
    /// this long, so quitting it later does not bring it back.
    private static let patience: TimeInterval = 60
    /// launchd restarts Finder by itself. Open it only if that has not
    /// happened by now.
    private static let finderGrace: TimeInterval = 2

    private static var pending: [pid_t: AppRelaunch] = [:]

    private let running: NSRunningApplication
    private let url: URL
    private var observation: NSKeyValueObservation?

    private init(_ running: NSRunningApplication, url: URL) {
        self.running = running
        self.url = url
    }

    /// `force` skips the app's own quit handling, for Finder (which has no
    /// Quit) and apps that stopped responding.
    static func relaunch(_ running: NSRunningApplication, url: URL, force: Bool) {
        let pid = running.processIdentifier
        guard pending[pid] == nil else { return }
        let job = AppRelaunch(running, url: url)
        pending[pid] = job
        job.observation = running.observe(\.isTerminated, options: [.new]) { _, _ in
            DispatchQueue.main.async { finish(pid) }
        }
        logger.info("relaunching \(running.localizedName ?? "?", privacy: .public) (force: \(force))")
        guard force ? running.forceTerminate() : running.terminate() else {
            logger.error("relaunch: the quit request was refused")
            pending[pid] = nil
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + patience) {
            guard pending[pid] === job else { return }
            logger.info("relaunch given up: the app is still open")
            pending[pid] = nil
        }
    }

    private static func finish(_ pid: pid_t) {
        guard let job = pending[pid], job.running.isTerminated else { return }
        pending[pid] = nil
        guard job.running.bundleIdentifier == finderID else { return open(job.url, activates: true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + finderGrace) {
            guard NSRunningApplication.runningApplications(withBundleIdentifier: finderID).isEmpty else { return }
            open(job.url, activates: false)
        }
    }

    private static func open(_ url: URL, activates: Bool) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activates
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error { logger.error("relaunch: open failed: \(error.localizedDescription, privacy: .public)") }
        }
    }
}
