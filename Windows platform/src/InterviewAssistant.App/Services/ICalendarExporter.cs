using System.Globalization;
using System.Text;
using InterviewAssistant.Models;

namespace InterviewAssistant.Services;

public static class ICalendarExporter
{
    public static string Create(ScheduledInterviewModel interview, IEnumerable<string>? knowledgeBaseNames = null)
    {
        var title = $"Interview: {interview.Company} · {interview.Role} ({interview.Round})";
        var descriptionParts = new List<string>();
        if (!string.IsNullOrWhiteSpace(interview.Location)) descriptionParts.Add(interview.Location);
        if (!string.IsNullOrWhiteSpace(interview.Notes)) descriptionParts.Add(interview.Notes);
        var names = knowledgeBaseNames?.Where(x => !string.IsNullOrWhiteSpace(x)).ToArray() ?? [];
        if (names.Length > 0) descriptionParts.Add("Knowledge bases: " + string.Join(", ", names));
        var end = interview.StartAt.AddMinutes(Math.Max(1, interview.DurationMinutes));
        string[] lines = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Jomi//Interview Schedule//EN", "CALSCALE:GREGORIAN", "METHOD:PUBLISH",
            "BEGIN:VEVENT", $"UID:{interview.Id:D}@jomi.app", $"DTSTAMP:{Utc(interview.UpdatedAt)}",
            $"DTSTART:{Utc(interview.StartAt)}", $"DTEND:{Utc(end)}", $"SUMMARY:{Escape(title)}",
            $"LOCATION:{Escape(interview.Location)}", $"DESCRIPTION:{Escape(string.Join("\n", descriptionParts))}",
            "BEGIN:VALARM", "TRIGGER:-P1D", "ACTION:DISPLAY", $"DESCRIPTION:{Escape(title)}", "END:VALARM",
            "BEGIN:VALARM", "TRIGGER:-PT1H", "ACTION:DISPLAY", $"DESCRIPTION:{Escape(title)}", "END:VALARM",
            "END:VEVENT", "END:VCALENDAR"
        ];
        return string.Join("\r\n", lines.SelectMany(Fold)) + "\r\n";
    }

    public static byte[] CreateBytes(ScheduledInterviewModel interview, IEnumerable<string>? knowledgeBaseNames = null) =>
        new UTF8Encoding(false).GetBytes(Create(interview, knowledgeBaseNames));

    private static string Utc(DateTimeOffset value) => value.UtcDateTime.ToString("yyyyMMdd'T'HHmmss'Z'", CultureInfo.InvariantCulture);

    private static string Escape(string? value) => (value ?? "").Replace("\\", "\\\\")
        .Replace(";", "\\;").Replace(",", "\\,").Replace("\r\n", "\\n").Replace("\n", "\\n").Replace("\r", "\\n");

    private static IEnumerable<string> Fold(string line)
    {
        var current = new StringBuilder();
        var byteCount = 0;
        var first = true;
        foreach (var rune in line.EnumerateRunes())
        {
            var text = rune.ToString();
            var bytes = Encoding.UTF8.GetByteCount(text);
            var limit = first ? 75 : 74;
            if (byteCount + bytes > limit)
            {
                yield return (first ? "" : " ") + current;
                first = false;
                current.Clear();
                byteCount = 0;
            }
            current.Append(text);
            byteCount += bytes;
        }
        yield return (first ? "" : " ") + current;
    }
}
