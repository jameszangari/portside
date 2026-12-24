import Foundation

/// App name, author, version, and repo in one place. The Settings header and
/// the update checker read them. Version and build details come from the
/// generated `BuildInfo.swift`; edit the version in VERSION at the repo root.
enum AppInfo {
    static let name = "Portside"
    static let author = "James Cliff"
    static let version = BuildInfo.version
    static let commit = BuildInfo.commit
    static let isDirty = BuildInfo.isDirty
    static let isRelease = BuildInfo.isRelease
    static let repoURL = URL(string: "https://github.com/jameszangari/portside")!
    static let bundleIdentifier = "com.james.portside"
    /// Developer ID team that signs release builds. Updates signed by anyone else are refused.
    static let releaseTeamID = "WNZ8H4UHQE"

    /// Set for a local build (scripts/build-app.sh without --notarize, or
    /// `swift run`), nil for a release.
    static let dev = DevBuild.current()

    /// Short hash for dirty or unreleased builds ("abc1234", "abc1234-dirty"),
    /// nil for a clean release or when the commit is unknown.
    static var buildSuffix: String? {
        if let dev { return dev.commitLabel ?? "dev" }
        guard commit != "unknown", !isRelease else { return nil }
        return isDirty == true ? "\(commit)-dirty" : commit
    }

    /// "Version 0.1.0 by James Cliff", plus " (abc1234)" when not a clean release.
    static var versionLine: String {
        let line = "Version \(version) by \(author)"
        if let dev { return "\(line) (dev build: \(dev.summary()))" }
        guard let buildSuffix else { return line }
        return "\(line) (\(buildSuffix))"
    }
}

/// Which local build is running, from the stamp scripts/build-app.sh writes
/// into Info.plist. The committed BuildInfo.swift is only refreshed at
/// release, so it cannot tell two local builds apart.
struct DevBuild: Equatable {
    var commit: String?
    var branch: String?
    var dirty = false
    var built: Date?

    /// "abc1234-dirty", or nil when the commit is unknown.
    var commitLabel: String? {
        commit.map { dirty ? "\($0)-dirty" : $0 }
    }

    /// "fix/crash · abc1234-dirty · built 3:42 PM" (date added when not today).
    func summary(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        var parts = [branch, commitLabel].compactMap { $0?.isEmpty == false ? $0 : nil }
        if let built {
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            let time = built.formatted(style.hour().minute())
            parts.append(calendar.isDate(built, inSameDayAs: now) ? "built \(time)" : "built \(built.formatted(style.month(.abbreviated).day())) \(time)")
        }
        return parts.isEmpty ? "local build" : parts.joined(separator: " · ")
    }

    /// From an app's Info.plist; a binary run outside an app bundle
    /// (`swift run`) is a dev build dated by its file. Pure for tests.
    static func from(info: [String: Any]?, inAppBundle: Bool, executableDate: Date?) -> DevBuild? {
        guard inAppBundle else { return DevBuild(built: executableDate) }
        guard let info, info["PortsideDevBuild"] as? Bool == true else { return nil }
        return DevBuild(
            commit: info["PortsideBuildCommit"] as? String,
            branch: info["PortsideBuildBranch"] as? String,
            dirty: info["PortsideBuildDirty"] as? Bool ?? false,
            built: (info["PortsideBuildDate"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
        )
    }

    static func current() -> DevBuild? {
        let executable = Bundle.main.executableURL
        let date = executable.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        return from(info: Bundle.main.infoDictionary, inAppBundle: Bundle.main.bundleURL.pathExtension == "app", executableDate: date)
    }
}
