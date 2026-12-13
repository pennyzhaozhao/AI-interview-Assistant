import XCTest
@testable import InterviewAssistant

final class ScheduleLogicTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }()

    func testGroupingUsesLocalCalendarDays() throws {
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15)))
        XCTAssertEqual(ScheduleLogic.group(for: now.addingTimeInterval(60), now: now, calendar: calendar), .today)
        XCTAssertEqual(ScheduleLogic.group(for: calendar.date(byAdding: .day, value: 1, to: now)!, now: now, calendar: calendar), .tomorrow)
        XCTAssertEqual(ScheduleLogic.group(for: calendar.date(byAdding: .day, value: 7, to: now)!, now: now, calendar: calendar), .withinSevenDays)
        XCTAssertEqual(ScheduleLogic.group(for: calendar.date(byAdding: .day, value: 8, to: now)!, now: now, calendar: calendar), .later)
        XCTAssertEqual(ScheduleLogic.group(for: now.addingTimeInterval(-1), now: now, calendar: calendar), .past)
    }

    func testCountdownTransitions() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(ScheduleLogic.countdown(to: now.addingTimeInterval(49 * 3_600), now: now), .inDays(3))
        XCTAssertEqual(ScheduleLogic.countdown(to: now.addingTimeInterval(61 * 60), now: now), .inHours(2))
        XCTAssertEqual(ScheduleLogic.countdown(to: now.addingTimeInterval(61), now: now), .inMinutes(2))
        XCTAssertEqual(ScheduleLogic.countdown(to: now.addingTimeInterval(-30), now: now), .started)
        XCTAssertEqual(ScheduleLogic.countdown(to: now.addingTimeInterval(-3_601), now: now), .elapsed)
    }

    func testDuplicateKeepsTimeAndContentButResetsIdentityAndStatus() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let source = ScheduledInterview(company: "Jomi", role: "Engineer", round: "二面", startAt: start,
                                        status: .failed, knowledgeBaseIds: [UUID()], jobDescription: "JD",
                                        companyInfo: "Info", notes: "Notes", calendarEventId: "event")
        let copy = ScheduleLogic.duplicateForNextRound(source, now: start.addingTimeInterval(1))
        XCTAssertNotEqual(copy.id, source.id)
        XCTAssertEqual(copy.round, "三面")
        XCTAssertEqual(copy.startAt, source.startAt)
        XCTAssertEqual(copy.status, .pending)
        XCTAssertEqual(copy.knowledgeBaseIds, source.knowledgeBaseIds)
        XCTAssertNil(copy.calendarEventId)
    }

    func testICSHasStableUIDUtcDatesAndTwoAlerts() {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let interview = ScheduledInterview(id: id, company: "Jomi, Inc", role: "Engineer", round: "Final",
                                           startAt: start, durationMinutes: 60, location: "https://meet.example/a;b",
                                           notes: "Line 1\nLine 2", updatedAt: start)
        let text = ICalendarExporter.string(for: interview, knowledgeBaseNames: ["Resume"])
        XCTAssertTrue(text.contains("UID:11111111-2222-3333-4444-555555555555@jomi.app"))
        XCTAssertTrue(text.contains("DTSTART:20270115T080000Z"))
        XCTAssertTrue(text.contains("TRIGGER:-P1D"))
        XCTAssertTrue(text.contains("TRIGGER:-PT1H"))
        XCTAssertTrue(text.contains("Jomi\\, Inc"))
        XCTAssertTrue(text.hasSuffix("\r\n"))
        XCTAssertFalse(text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }
}
