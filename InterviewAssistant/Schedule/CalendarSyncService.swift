import Foundation

#if os(macOS)
import EventKit

enum CalendarSyncError: LocalizedError {
    case accessDenied
    case noWritableCalendar

    var errorDescription: String? {
        switch self {
        case .accessDenied: L.t("Calendar access is off. Enable it in System Settings › Privacy & Security › Calendars, or export an .ics file instead.")
        case .noWritableCalendar: L.t("No writable system calendar is available.")
        }
    }
}

@MainActor
final class CalendarSyncService {
    static let shared = CalendarSyncService()
    private let store = EKEventStore()

    func sync(_ interview: ScheduledInterview, knowledgeBaseNames: [String]) async throws {
        guard try await requestAccess() else {
            JomiCenter.post("calendar.denied")
            throw CalendarSyncError.accessDenied
        }
        let event: EKEvent
        if let identifier = interview.calendarEventId, let existing = store.event(withIdentifier: identifier) {
            event = existing
        } else {
            event = EKEvent(eventStore: store)
            guard let calendar = store.defaultCalendarForNewEvents else { throw CalendarSyncError.noWritableCalendar }
            event.calendar = calendar
        }
        event.title = "\(L.t("Interview")): \(interview.company) · \(interview.role) (\(interview.round))"
        event.startDate = interview.startAt
        event.endDate = interview.startAt.addingTimeInterval(TimeInterval(max(1, interview.durationMinutes) * 60))
        event.location = interview.location
        var notes = [interview.location, interview.notes].filter { !$0.isEmpty }
        if !knowledgeBaseNames.isEmpty { notes.append("\(L.t("Knowledge Base")): \(knowledgeBaseNames.joined(separator: ", "))") }
        event.notes = notes.joined(separator: "\n")
        event.alarms = [EKAlarm(relativeOffset: -86_400), EKAlarm(relativeOffset: -3_600)]
        try store.save(event, span: .thisEvent, commit: true)
        interview.calendarEventId = event.eventIdentifier
        interview.calendarSyncEnabled = true
        interview.updatedAt = .now
    }

    func delete(eventIdentifier: String?) async throws {
        guard let eventIdentifier, !eventIdentifier.isEmpty else { return }
        guard try await requestAccess() else {
            JomiCenter.post("calendar.denied")
            throw CalendarSyncError.accessDenied
        }
        guard let event = store.event(withIdentifier: eventIdentifier) else { return }
        try store.remove(event, span: .thisEvent, commit: true)
    }

    private func requestAccess() async throws -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return true
        case .denied, .restricted: return false
        case .notDetermined, .writeOnly: return try await store.requestFullAccessToEvents()
        @unknown default: return false
        }
    }
}
#endif
