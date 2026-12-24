import AppKit
import EventKit
import SwiftUI
import os.log

/// Today's date plus the next event in the coming 24 hours. Calendar access
/// is only requested when the user clicks the widget, never on launch.
final class CalendarWidget: DockWidget {
    static let kind = "calendar"
    let name = "Calendar"
    var hoverTitle: String {
        let date = today.formatted(.dateTime.weekday(.wide).month().day())
        switch access {
        case .unknown: return "\(date) · Click to connect Calendar"
        case .denied: return "\(date) · Calendar access denied · Click for Settings"
        case .granted:
            guard let next else { return "\(date) · No upcoming events" }
            let time = next.isAllDay ? "All day" : next.start.formatted(.dateTime.hour().minute())
            return "\(date) · \(next.title) · \(time)"
        }
    }
    let icon = Image(systemName: "calendar")
    let size = WidgetSize.medium
    let refreshInterval: TimeInterval = 60
    let alignsRefreshToInterval = true

    struct NextEvent: Equatable {
        var title: String
        var start: Date
        var isAllDay: Bool
        var color: Color
        var end: Date? = nil
        /// A video meeting link from the event's URL, location or notes.
        var meeting: URL? = nil
    }

    enum Access { case unknown, granted, denied }

    @Published private(set) var today = Date()
    @Published private(set) var next: NextEvent?
    /// The next three events, `next` first (Notch Shelf card).
    @Published private(set) var upcoming: [NextEvent] = []
    @Published private(set) var access: Access = .unknown

    private var requestingAccess = false
    private var store: EKEventStore?
    private var changeObserver: NSObjectProtocol?
    private let logger = Logger(subsystem: "com.james.portside", category: "Widgets")

    func start() {
        refresh()
    }

    func stop() {
        if let changeObserver {
            NotificationCenter.default.removeObserver(changeObserver)
        }
        changeObserver = nil
        store = nil
    }

    func refresh() {
        updateAccess()
        today = Date()
        guard access == .granted, let store else {
            next = nil
            upcoming = []
            return
        }
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(24 * 3600), calendars: nil)
        let upcoming = store.events(matching: predicate)
            .filter { $0.endDate > now }
            .sorted { lhs, rhs in
                // Timed events first, all-day events only if nothing else.
                if lhs.isAllDay != rhs.isAllDay { return !lhs.isAllDay }
                return lhs.startDate < rhs.startDate
            }
        self.upcoming = upcoming.prefix(3).map {
            NextEvent(title: $0.title ?? "Untitled", start: $0.startDate, isAllDay: $0.isAllDay,
                      color: Color(nsColor: $0.calendar?.color ?? .systemRed), end: $0.endDate,
                      meeting: Self.meetingLink(url: $0.url, texts: [$0.location, $0.notes]))
        }
        next = self.upcoming.first
    }

    private static let meetingHosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "facetime.apple.com", "whereby.com", "around.co"]

    /// The event's own URL if it is a meeting, else the first meeting link
    /// in its location or notes.
    static func meetingLink(url: URL?, texts: [String?]) -> URL? {
        func isMeeting(_ url: URL) -> Bool {
            guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
            return meetingHosts.contains { host == $0 || host.hasSuffix("." + $0) }
        }
        if let url, isMeeting(url) { return url }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in texts.compactMap({ $0 }) {
            let range = NSRange(text.startIndex..., in: text)
            if let link = detector.matches(in: text, range: range).compactMap(\.url).first(where: isMeeting) { return link }
        }
        return nil
    }

    /// Opens the calendar app, or asks for access first (same as a click).
    func openCalendar() { activate() }

    func activate() {
        guard !requestingAccess else { return }
        refresh()
        let status = EKEventStore.authorizationStatus(for: .event)
        logger.info("calendar: click authorization=\(status.rawValue) bundled=\(Bundle.main.bundleURL.pathExtension == "app")")
        switch status {
        case .notDetermined, .writeOnly:
            // A bare SPM process inherits its terminal's privacy identity.
            // Its embedded usage string cannot fix the terminal's consent.
            guard Bundle.main.bundleURL.pathExtension == "app" else {
                showAccessHelp("Quit this development build and open the signed Portside.app. macOS assigns Calendar permission to the terminal when Portside runs through swift run.")
                return
            }
            requestingAccess = true
            let store = eventStore()
            logger.info("calendar: requesting access")
            store.requestFullAccessToEvents { [weak self] granted, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.requestingAccess = false
                    self.logger.info("calendar: access granted=\(granted) error=\(error?.localizedDescription ?? "none", privacy: .public)")
                    self.refresh()
                    if !granted {
                        self.showAccessHelp(error?.localizedDescription
                            ?? "Calendar access was not granted. Enable full Calendar access for Portside in System Settings > Privacy & Security > Calendars.")
                    }
                }
            }
        case .fullAccess:
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        default:
            openPrivacySettings()
        }
    }

    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showAccessHelp(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Calendar connection needs attention"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Calendar Settings")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { openPrivacySettings() }
    }

    /// Keep the requesting store alive and reuse it for event reads.
    private func eventStore() -> EKEventStore {
        if let store { return store }
        let store = EKEventStore()
        self.store = store
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in self?.refresh() }
        return store
    }

    private func updateAccess() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            access = .granted
            _ = eventStore()
        case .notDetermined, .writeOnly:
            access = .unknown
        default:
            access = .denied
        }
    }

    var body: some View {
        CalendarView(today: today, next: next, access: access)
    }
}

extension CalendarWidget {
    /// Made-up values, for Settings.
    static var sample: some View {
        let noon = Calendar.current.date(bySettingHour: 12, minute: 30, second: 0, of: Date()) ?? Date()
        return CalendarView(today: Date(), next: NextEvent(title: "Lunch", start: noon, isAllDay: false, color: .red), access: .granted)
    }
}

private struct CalendarView: View {
    let today: Date
    let next: CalendarWidget.NextEvent?
    let access: CalendarWidget.Access
    @Environment(\.dockTileSize) private var tile
    @Environment(\.widgetSize) private var chosen

    var body: some View {
        if WidgetSize.resolved(chosen, natural: .medium) == .small {
            square
        } else {
            wide
        }
    }

    private var dateFace: some View {
        VStack(spacing: tile * 0.03) {
            if tile >= 44 {
                Text(today, format: .dateTime.weekday(.abbreviated))
                    .font(.system(size: WidgetTypography.fontSize(6, tile: tile), weight: .medium))
                    .foregroundStyle(.red)
            }
            Text(today, format: .dateTime.day())
                .font(.system(size: WidgetTypography.fontSize(15, tile: tile), weight: .medium))
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .padding(.top, tile < 44 ? tile * 0.09 : 0)
                .overlay(alignment: .top) {
                    if tile < 44 {
                        Capsule().fill(.red).frame(height: max(1.5, tile * 0.06))
                    }
                }
        }
        .overlay(alignment: .bottomTrailing) {
            if let next {
                Circle().fill(next.color)
                    .frame(width: tile * 0.12, height: tile * 0.12)
                    .offset(x: tile * 0.16)
            }
        }
    }

    private var square: some View {
        WidgetTile(size: .small) { dateFace }
    }

    private var wide: some View {
        WidgetTile(size: .medium) {
            HStack(spacing: tile * 0.1) {
                dateFace.frame(width: tile * 0.65)
                if tile < 44 {
                    Image(systemName: access == .granted ? (next == nil ? "calendar" : "calendar.badge.clock") : "calendar.badge.exclamationmark")
                        .font(.system(size: WidgetTypography.fontSize(15, tile: tile), weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: tile * 0.06) {
                        Text(primaryLine)
                            .font(.system(size: WidgetTypography.fontSize(6.5, tile: tile), weight: .medium))
                        Text(secondaryLine)
                            .font(.system(size: WidgetTypography.fontSize(6, tile: tile)))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, tile * 0.10)
        }
    }

    private var primaryLine: String {
        switch access {
        case .unknown: return "Calendar"
        case .denied: return "No access"
        case .granted: return next?.title ?? "No events"
        }
    }

    private var secondaryLine: String {
        switch access {
        case .unknown: return "Connect"
        case .denied: return "Settings"
        case .granted:
            guard let next else { return "Next 24 hours" }
            if next.isAllDay { return "All day" }
            if next.start <= Date() { return "Now" }
            return next.start.formatted(.dateTime.hour().minute())
        }
    }
}
