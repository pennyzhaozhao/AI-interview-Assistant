using InterviewAssistant.Models;

namespace InterviewAssistant.Services;

public enum ScheduleGroup { Today, Tomorrow, WithinSevenDays, Later, Past }
public enum ScheduleCountdownKind { Days, Hours, Minutes, Started, Elapsed }
public readonly record struct ScheduleCountdown(ScheduleCountdownKind Kind, int Value = 0);

public static class ScheduleLogic
{
    public static ScheduleGroup Group(DateTimeOffset date, DateTimeOffset now)
    {
        if (date < now) return ScheduleGroup.Past;
        var localDate = date.ToLocalTime().Date;
        var localNow = now.ToLocalTime().Date;
        if (localDate == localNow) return ScheduleGroup.Today;
        if (localDate == localNow.AddDays(1)) return ScheduleGroup.Tomorrow;
        return (localDate - localNow).TotalDays <= 7 ? ScheduleGroup.WithinSevenDays : ScheduleGroup.Later;
    }

    public static ScheduleCountdown Countdown(DateTimeOffset start, int durationMinutes, DateTimeOffset now)
    {
        var remaining = start - now;
        if (remaining <= TimeSpan.Zero)
            return now < start.AddMinutes(Math.Max(1, durationMinutes))
                ? new(ScheduleCountdownKind.Started)
                : new(ScheduleCountdownKind.Elapsed);
        if (remaining.TotalDays >= 1) return new(ScheduleCountdownKind.Days, Math.Max(1, (int)Math.Ceiling(remaining.TotalDays)));
        if (remaining.TotalHours >= 1) return new(ScheduleCountdownKind.Hours, Math.Max(1, (int)Math.Ceiling(remaining.TotalHours)));
        return new(ScheduleCountdownKind.Minutes, Math.Max(1, (int)Math.Ceiling(remaining.TotalMinutes)));
    }

    public static bool HasConflict(DateTimeOffset start, Guid? excludingId, IEnumerable<ScheduledInterviewModel> interviews) =>
        interviews.Any(x => x.Id != excludingId && Math.Abs((x.StartAt - start).TotalHours) < 2);

    public static bool CanJoinMeeting(ScheduledInterviewModel interview, DateTimeOffset now) =>
        interview.Mode == ScheduledInterviewMode.Online && !string.IsNullOrWhiteSpace(interview.Location) &&
        now >= interview.StartAt.AddMinutes(-30) && now <= interview.StartAt.AddMinutes(Math.Max(1, interview.DurationMinutes));

    public static string NextRound(string round)
    {
        var value = (round ?? "").Trim();
        var chinese = new Dictionary<string, string> {
            ["笔试"] = "一面", ["一面"] = "二面", ["二面"] = "三面", ["三面"] = "终面", ["终面"] = "HR 面"
        };
        if (chinese.TryGetValue(value, out var next)) return next;
        var english = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase) {
            ["written test"] = "First round", ["first round"] = "Second round", ["second round"] = "Third round",
            ["third round"] = "Final round", ["final round"] = "HR round"
        };
        if (english.TryGetValue(value, out next)) return next;
        var match = System.Text.RegularExpressions.Regex.Match(value, @"\d+$");
        if (match.Success && int.TryParse(match.Value, out var number))
            return value[..match.Index] + (number + 1);
        return string.IsNullOrEmpty(value) ? "一面" : value + " 2";
    }

    public static ScheduledInterviewModel DuplicateForNextRound(ScheduledInterviewModel source, DateTimeOffset now) => new()
    {
        Company = source.Company, Role = source.Role, Round = NextRound(source.Round), StartAt = source.StartAt,
        DurationMinutes = source.DurationMinutes, Mode = source.Mode, Location = source.Location,
        Status = ScheduledInterviewStatus.Pending, KnowledgeBaseIds = [.. source.KnowledgeBaseIds],
        JobDescription = source.JobDescription, CompanyInfo = source.CompanyInfo, Notes = source.Notes,
        CalendarSyncEnabled = source.CalendarSyncEnabled, CalendarEventId = null,
        CreatedBy = ScheduledInterviewCreator.User, CreatedAt = now, UpdatedAt = now
    };
}
