namespace InterviewAssistant.Services;

public sealed record QuestionTranslationLanguage(string Code, string Name)
{
    public string Label => LocalizationManager.Text(Name);
}

public static class QuestionTranslationLanguages
{
    private static readonly QuestionTranslationLanguage[] Languages =
    [
        new("auto", "Auto-detect"), new("en", "English"), new("zh-Hans", "Simplified Chinese"),
        new("zh-Hant", "Traditional Chinese"), new("ja", "Japanese"), new("ko", "Korean"),
        new("fr", "French"), new("de", "German"), new("es", "Spanish")
    ];
    public static IReadOnlyList<QuestionTranslationLanguage> Sources { get; } = Languages.Take(3).ToArray();
    public static IReadOnlyList<QuestionTranslationLanguage> Targets { get; } = Languages.Skip(1).ToArray();

    public static QuestionTranslationLanguage Source(string? code) => Sources.FirstOrDefault(item => item.Code == code) ?? Sources[1];
    public static QuestionTranslationLanguage Target(string? code) => Targets.FirstOrDefault(item => item.Code == code) ?? Targets[1];
}
