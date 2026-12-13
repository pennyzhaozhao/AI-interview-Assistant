using InterviewAssistant.Models;
using InterviewAssistant.Services;

namespace InterviewAssistant.Rag.Tests;

public sealed class ScheduleLogicTests
{
    private static readonly DateTimeOffset Now = new(2026, 12, 13, 15, 0, 0, TimeSpan.Zero);

    [Fact]
    public void GroupsAndCountsDownInterviews()
    {
        Assert.Equal(ScheduleGroup.Today, ScheduleLogic.Group(Now.AddMinutes(1), Now));
        Assert.Equal(ScheduleGroup.Tomorrow, ScheduleLogic.Group(Now.AddDays(1), Now));
        Assert.Equal(ScheduleGroup.WithinSevenDays, ScheduleLogic.Group(Now.AddDays(7), Now));
        Assert.Equal(ScheduleGroup.Later, ScheduleLogic.Group(Now.AddDays(8), Now));
        Assert.Equal(ScheduleGroup.Past, ScheduleLogic.Group(Now.AddSeconds(-1), Now));
        Assert.Equal(new(ScheduleCountdownKind.Days, 3), ScheduleLogic.Countdown(Now.AddHours(49), 60, Now));
        Assert.Equal(new(ScheduleCountdownKind.Hours, 2), ScheduleLogic.Countdown(Now.AddMinutes(61), 60, Now));
        Assert.Equal(new(ScheduleCountdownKind.Minutes, 2), ScheduleLogic.Countdown(Now.AddSeconds(61), 60, Now));
        Assert.Equal(new(ScheduleCountdownKind.Started), ScheduleLogic.Countdown(Now.AddMinutes(-1), 60, Now));
        Assert.Equal(new(ScheduleCountdownKind.Elapsed), ScheduleLogic.Countdown(Now.AddMinutes(-61), 60, Now));
    }

    [Fact]
    public void CopyForNextRoundPreservesTimeAndResetsState()
    {
        var source = new ScheduledInterviewModel {
            Company = "Jomi", Role = "Engineer", Round = "二面", StartAt = Now,
            Status = ScheduledInterviewStatus.Failed, CalendarEventId = "event",
            KnowledgeBaseIds = [Guid.NewGuid()], JobDescription = "JD", Notes = "Notes"
        };
        var copy = ScheduleLogic.DuplicateForNextRound(source, Now.AddSeconds(1));
        Assert.NotEqual(source.Id, copy.Id);
        Assert.Equal("三面", copy.Round);
        Assert.Equal(source.StartAt, copy.StartAt);
        Assert.Equal(ScheduledInterviewStatus.Pending, copy.Status);
        Assert.Equal(source.KnowledgeBaseIds, copy.KnowledgeBaseIds);
        Assert.Null(copy.CalendarEventId);
    }

    [Fact]
    public void IcsUsesStableUidCrlfAndTwoReminders()
    {
        var interview = new ScheduledInterviewModel {
            Id = Guid.Parse("11111111-2222-3333-4444-555555555555"), Company = "Jomi, Inc",
            Role = "Engineer", Round = "Final", StartAt = new(2027, 1, 15, 8, 0, 0, TimeSpan.Zero),
            DurationMinutes = 60, Location = "https://meet.example/a;b", Notes = "Line 1\nLine 2", UpdatedAt = Now
        };
        var text = ICalendarExporter.Create(interview, ["Resume"]);
        Assert.Contains("UID:11111111-2222-3333-4444-555555555555@jomi.app", text);
        Assert.Contains("DTSTART:20270115T080000Z", text);
        Assert.Contains("TRIGGER:-P1D", text);
        Assert.Contains("TRIGGER:-PT1H", text);
        Assert.Contains("Jomi\\, Inc", text);
        Assert.EndsWith("\r\n", text);
        Assert.DoesNotContain("\n", text.Replace("\r\n", ""));
    }
}
