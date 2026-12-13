import Foundation

enum ScheduleFilter: String, CaseIterable, Identifiable {
    case upcoming
    case past
    case all

    var id: String { rawValue }
}

enum ScheduleGroup: Int, CaseIterable, Comparable {
    case today
    case tomorrow
    case withinSevenDays
    case later
    case past

    static func < (lhs: ScheduleGroup, rhs: ScheduleGroup) -> Bool { lhs.rawValue < rhs.rawValue }
}

enum ScheduleCountdown: Equatable {
    case inDays(Int)
    case inHours(Int)
    case inMinutes(Int)
    case started
    case elapsed
}

enum ScheduleLogic {
    static func group(for date: Date, now: Date = .now, calendar: Calendar = .current) -> ScheduleGroup {
        if date < now { return .past }
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) { return .tomorrow }
        let today = calendar.startOfDay(for: now)
        let dateDay = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: today, to: dateDay).day ?? 0
        return days <= 7 ? .withinSevenDays : .later
    }

    static func countdown(to start: Date, durationMinutes: Int = 60, now: Date = .now) -> ScheduleCountdown {
        let remaining = start.timeIntervalSince(now)
        if remaining <= 0 {
            let end = start.addingTimeInterval(TimeInterval(max(1, durationMinutes) * 60))
            return now < end ? .started : .elapsed
        }
        if remaining >= 86_400 { return .inDays(max(1, Int(ceil(remaining / 86_400)))) }
        if remaining >= 3_600 { return .inHours(max(1, Int(ceil(remaining / 3_600)))) }
        return .inMinutes(max(1, Int(ceil(remaining / 60))))
    }

    static func hasConflict(start: Date, excluding id: UUID? = nil,
                            interviews: [ScheduledInterview]) -> Bool {
        interviews.contains {
            $0.id != id && abs($0.startAt.timeIntervalSince(start)) < 2 * 60 * 60
        }
    }

    static func canJoinMeeting(_ interview: ScheduledInterview, now: Date = .now) -> Bool {
        guard interview.mode == .online, !interview.location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let opens = interview.startAt.addingTimeInterval(-30 * 60)
        let closes = interview.startAt.addingTimeInterval(TimeInterval(max(1, interview.durationMinutes) * 60))
        return now >= opens && now <= closes
    }

    static func nextRound(from round: String) -> String {
        let trimmed = round.trimmingCharacters(in: .whitespacesAndNewlines)
        let chinese: [String: String] = ["笔试": "一面", "一面": "二面", "二面": "三面", "三面": "终面", "终面": "HR 面"]
        if let next = chinese[trimmed] { return next }
        let english: [String: String] = [
            "written test": "First round", "first round": "Second round", "second round": "Third round",
            "third round": "Final round", "final round": "HR round"
        ]
        if let next = english[trimmed.lowercased()] { return next }
        if let number = trailingNumber(in: trimmed) {
            return trimmed.replacingOccurrences(of: "\(number)", with: "\(number + 1)", options: .backwards)
        }
        return trimmed.isEmpty ? "一面" : "\(trimmed) 2"
    }

    static func duplicateForNextRound(_ source: ScheduledInterview, now: Date = .now) -> ScheduledInterview {
        ScheduledInterview(company: source.company, role: source.role, round: nextRound(from: source.round),
                           startAt: source.startAt, durationMinutes: source.durationMinutes, mode: source.mode,
                           location: source.location, status: .pending, knowledgeBaseIds: source.knowledgeBaseIds,
                           jobDescription: source.jobDescription, companyInfo: source.companyInfo, notes: source.notes,
                           calendarSyncEnabled: source.calendarSyncEnabled, createdBy: .user,
                           createdAt: now, updatedAt: now)
    }

    private static func trailingNumber(in value: String) -> Int? {
        guard let range = value.range(of: #"\d+$"#, options: .regularExpression) else { return nil }
        return Int(value[range])
    }
}
