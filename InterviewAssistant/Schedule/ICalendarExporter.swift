import Foundation

enum ICalendarExporter {
    static func data(for interview: ScheduledInterview, knowledgeBaseNames: [String] = [],
                     productID: String = "-//Jomi//Interview Schedule//EN") -> Data {
        Data(string(for: interview, knowledgeBaseNames: knowledgeBaseNames, productID: productID).utf8)
    }

    static func string(for interview: ScheduledInterview, knowledgeBaseNames: [String] = [],
                       productID: String = "-//Jomi//Interview Schedule//EN") -> String {
        let end = interview.startAt.addingTimeInterval(TimeInterval(max(1, interview.durationMinutes) * 60))
        var descriptionParts = [interview.location, interview.notes]
        if !knowledgeBaseNames.isEmpty {
            descriptionParts.append("Knowledge bases: \(knowledgeBaseNames.joined(separator: ", "))")
        }
        let description = descriptionParts.filter { !$0.isEmpty }.joined(separator: "\n")
        let title = "Interview: \(interview.company) · \(interview.role) (\(interview.round))"
        let lines = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:\(productID)", "CALSCALE:GREGORIAN", "METHOD:PUBLISH",
            "BEGIN:VEVENT", "UID:\(interview.id.uuidString.lowercased())@jomi.app",
            "DTSTAMP:\(utcString(interview.updatedAt))", "DTSTART:\(utcString(interview.startAt))", "DTEND:\(utcString(end))",
            "SUMMARY:\(escape(title))", "LOCATION:\(escape(interview.location))", "DESCRIPTION:\(escape(description))",
            "BEGIN:VALARM", "TRIGGER:-P1D", "ACTION:DISPLAY", "DESCRIPTION:\(escape(title))", "END:VALARM",
            "BEGIN:VALARM", "TRIGGER:-PT1H", "ACTION:DISPLAY", "DESCRIPTION:\(escape(title))", "END:VALARM",
            "END:VEVENT", "END:VCALENDAR"
        ]
        return lines.flatMap(fold).joined(separator: "\r\n") + "\r\n"
    }

    private static func utcString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
    }

    private static func fold(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var byteCount = 0
        for character in line {
            let bytes = String(character).utf8.count
            let limit = result.isEmpty ? 75 : 74
            if byteCount + bytes > limit {
                result.append(result.isEmpty ? current : " " + current)
                current = String(character)
                byteCount = bytes
            } else {
                current.append(character)
                byteCount += bytes
            }
        }
        result.append(result.isEmpty ? current : " " + current)
        return result
    }
}
