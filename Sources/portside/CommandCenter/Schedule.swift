import AppKit
@preconcurrency import EventKit

/// Calendar access, read without asking; asks only from a button.
@MainActor
struct CalendarPermissionAdapter: PermissionAdapter {
    let scope = PermissionScope.calendars
    let canRequest = true

    func currentState() -> PermissionState {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined, .writeOnly: return .notRequested
        case .denied: return .denied
        case .restricted: return .unavailable
        @unknown default: return .restrictedOrUnknown
        }
    }

    func request(forFeature feature: String) -> Bool {
        guard currentState() == .notRequested else {
            scope.openPrivacyPane()
            return true
        }
        let store = EKEventStore()
        // The closure keeps the store alive until macOS answers.
        store.requestFullAccessToEvents { [store] _, _ in _ = store }
        return true
    }
}

struct ScheduledEvent: Equatable, Sendable {
    let id: String
    let title: String
    let calendar: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let meeting: URL?
}

/// Your events for today and tomorrow: `schedule`, or an event's name. One
/// that is on now or starts within the hour is offered before you type.
@MainActor
final class ScheduleProvider: CommandCenterProvider {
    static let soon: TimeInterval = 3600
    nonisolated static let limit = 30
    var isActive = false
    private(set) var events: [ScheduledEvent] = []
    private let now: () -> Date
    private let read: @Sendable (Date, Date) async -> [ScheduledEvent]

    init(now: @escaping () -> Date = Date.init, read: @escaping @Sendable (Date, Date) async -> [ScheduledEvent] = { await ScheduleProvider.readCalendar(from: $0, to: $1) }) {
        self.now = now
        self.read = read
    }

    nonisolated static func readCalendar(from start: Date, to end: Date) async -> [ScheduledEvent] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let store = EKEventStore()
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .filter { $0.endDate > start && $0.status != .canceled }
            .sorted { ($0.isAllDay ? 1 : 0, $0.startDate) < ($1.isAllDay ? 1 : 0, $1.startDate) }
            .prefix(limit)
            .map { event in
                ScheduledEvent(id: "\(event.eventIdentifier ?? "")-\(Int(event.startDate.timeIntervalSince1970))", title: event.title ?? "Untitled",
                               calendar: event.calendar?.title ?? "", start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                               meeting: CalendarWidget.meetingLink(url: event.url, texts: [event.location, event.notes]))
            }
    }

    func opened(changed: @escaping @MainActor () -> Void) {
        guard isActive else { return }
        let start = now()
        let tomorrow = Calendar.current.date(byAdding: .day, value: 2, to: Calendar.current.startOfDay(for: start)) ?? start.addingTimeInterval(172_800)
        Task { [weak self, read] in
            let found = await read(start, tomorrow)
            guard let self, self.isActive, found != self.events else { return }
            self.events = found
            changed()
        }
    }

    func items(query: String, registry: CommandRegistry) -> [CommandCenterItem] {
        guard isActive else { return [] }
        let now = now()
        let reason = registry.reason(ScheduleModule.openCommand)
        return events.filter { $0.end > now }.enumerated().map { order, event in
            let isSoon = !event.isAllDay && event.start.timeIntervalSince(now) <= Self.soon
            var item = CommandCenterItem(
                id: .session("event", event.id), kind: .event, title: event.title, subtitle: Self.when(event, now: now),
                symbolName: event.meeting == nil ? "calendar" : "video", keywords: ["schedule", "calendar", "meeting", "event", "agenda", event.calendar],
                unavailableReason: reason, permissions: [PermissionScope.calendars.description],
                invocation: CommandInvocation(command: ScheduleModule.openCommand, input: .string(event.id)),
                primaryTitle: event.meeting == nil ? "Open Calendar" : "Join Meeting", copyValue: event.title, copyTitle: "Copy Title"
            )
            item.detail = event.isAllDay ? event.calendar : "\(event.start.formatted(date: .omitted, time: .shortened)) to \(event.end.formatted(date: .omitted, time: .shortened))"
            item.answerOrder = order
            item.showsUnprompted = isSoon
            item.facts = [
                CommandCenterFact(label: "Starts", value: event.start.formatted(date: .complete, time: event.isAllDay ? .omitted : .shortened)),
                CommandCenterFact(label: "Ends", value: event.end.formatted(date: .complete, time: event.isAllDay ? .omitted : .shortened)),
                CommandCenterFact(label: "Calendar", value: event.calendar),
                CommandCenterFact(label: "Meeting", value: event.meeting?.absoluteString ?? "No link"),
            ]
            return item
        }
    }

    static func when(_ event: ScheduledEvent, now: Date, calendar: Calendar = .current) -> String {
        if event.isAllDay { return calendar.isDate(event.start, inSameDayAs: now) || event.start < now ? "All day" : "Tomorrow" }
        if event.start <= now { return "Now" }
        let minutes = Int((event.start.timeIntervalSince(now) / 60).rounded(.up))
        if minutes < 60 { return "In \(minutes) min" }
        return calendar.isDate(event.start, inSameDayAs: now) ? "Today" : "Tomorrow"
    }

    func open(_ id: String) -> Result<String?, CommandFailure> {
        guard let event = events.first(where: { $0.id == id }) else { return .failure(CommandFailure(reason: "That event is no longer in your calendar.")) }
        let target = event.meeting ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal")
        guard let target, NSWorkspace.shared.open(target) else { return .failure(CommandFailure(reason: "It could not be opened.")) }
        return .success(nil)
    }
}

/// The optional `schedule` module. Off by default; needs Calendars.
@MainActor
final class ScheduleModule: PortsideModule {
    static let moduleID = ModuleID("schedule")!
    static let openCommand = CommandID("schedule.open")!

    let id = ScheduleModule.moduleID
    let title = "My Schedule"
    let summary = "See your next events and join a meeting with Return."
    let fallback = "The Calendar widget and Calendar work the same without it."
    let dependencies: [ModuleDependency] = [.module(CommandCenterModule.moduleID), .permission(.calendars)]
    private let provider: ScheduleProvider

    init(provider: ScheduleProvider) { self.provider = provider }

    func commands() -> [CommandDescriptor] {
        [CommandDescriptor(id: Self.openCommand, title: "Open Event", symbolName: "calendar", input: .string(maxLength: 1000),
                           requiredPermissions: [.calendars]) { [provider] input in
            guard case .string(let id) = input else { return .failure(CommandFailure(reason: "No event given.")) }
            return provider.open(id)
        }]
    }

    func start(_ context: ModuleContext) throws {
        provider.isActive = true
        context.onStop { [provider] in MainActor.assumeIsolated { provider.isActive = false } }
    }
}
