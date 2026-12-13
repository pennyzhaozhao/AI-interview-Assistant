using System.IO;
using System.Text.Json;
using InterviewAssistant.Models;

namespace InterviewAssistant.Services;

public sealed class AppDataStore
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DictionaryKeyPolicy = JsonNamingPolicy.CamelCase,
        Converters = { new System.Text.Json.Serialization.JsonStringEnumConverter(JsonNamingPolicy.CamelCase) }
    };

    private readonly SemaphoreSlim _saveLock = new(1, 1);
    private readonly object _scheduleLock = new();
    private CancellationTokenSource? _scheduledSave;

    public AppDataStore()
    {
        var defaultRoot = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "InterviewAssistant");
        StoragePointerPath = Path.Combine(defaultRoot, "storage-location.txt");
        var configuredDirectory = File.Exists(StoragePointerPath) ? File.ReadAllText(StoragePointerPath).Trim() : "";
        DataDirectory = Directory.Exists(configuredDirectory) ? configuredDirectory : Path.Combine(defaultRoot, "Data");
        DataPath = Path.Combine(DataDirectory, "interview-assistant.json");
    }

    private string StoragePointerPath { get; }
    public string DataDirectory { get; private set; }
    public string DataPath { get; private set; }
    public AppData Data { get; private set; } = new();
    public event Action? Changed;
    public event Action? DataReset;
    /// <summary>Raised after the storage folder changed, with the previous and the new folder.</summary>
    public event Action<string, string>? DataDirectoryChanged;

    public void NotifyDataReset()
    {
        Changed?.Invoke();
        DataReset?.Invoke();
    }

    public void ReleaseImportedFiles(IEnumerable<KnowledgeEntryModel> removed)
    {
        var candidates = removed.Select(ImportedFilePath).OfType<string>().Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        if (candidates.Count == 0) return;
        var stillUsed = Data.KnowledgeBases.SelectMany(kb => kb.Entries).Select(ImportedFilePath).OfType<string>()
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        var folder = Path.GetFullPath(Path.Combine(DataDirectory, "ImportedPDFs"));
        foreach (var path in candidates.Where(path => !stillUsed.Contains(path)))
        {
            if (!IsImportedPdfCopy(path, folder)) continue;
            try { if (File.Exists(path)) File.Delete(path); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    /// <summary>Copies the PDF copies referenced from <paramref name="oldFolder"/> into <paramref name="newFolder"/>
    /// and rewrites those entries' sources. An entry whose file cannot be copied keeps its old path, which still
    /// works. The old files stay where they are, like the rest of the old data folder.</summary>
    internal void MoveImportedPdfReferences(string oldFolder, string newFolder)
    {
        var from = Path.GetFullPath(oldFolder);
        var to = Path.GetFullPath(newFolder);
        if (string.Equals(from, to, StringComparison.OrdinalIgnoreCase)) return;
        foreach (var entry in Data.KnowledgeBases.SelectMany(kb => kb.Entries))
        {
            if (ImportedFilePath(entry) is not { } path || !IsImportedPdfCopy(path, from)) continue;
            try
            {
                var destination = Path.Combine(to, Path.GetFileName(path));
                if (!File.Exists(destination))
                {
                    if (!File.Exists(path)) continue;
                    Directory.CreateDirectory(to);
                    File.Copy(path, destination);
                }
                entry.Source = "pdf:" + destination;
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    private static string? ImportedFilePath(KnowledgeEntryModel entry) =>
        entry.Source.StartsWith("pdf:", StringComparison.OrdinalIgnoreCase) && entry.Source.Length > 4 ? entry.Source[4..] : null;

    private static bool IsImportedPdfCopy(string path, string folder)
    {
        try
        {
            return string.Equals(Path.GetDirectoryName(Path.GetFullPath(path)), folder, StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception)
        {
            return false;
        }
    }

    public async Task LoadAsync(CancellationToken cancellationToken = default)
    {
        Directory.CreateDirectory(DataDirectory);

        if (File.Exists(DataPath))
        {
            try
            {
                await using var stream = File.OpenRead(DataPath);
                Data = await JsonSerializer.DeserializeAsync<AppData>(stream, JsonOptions, cancellationToken) ?? new AppData();
            }
            catch (JsonException)
            {
                var backup = Path.Combine(DataDirectory, $"interview-assistant.invalid-{DateTime.Now:yyyyMMdd-HHmmss}.json");
                File.Copy(DataPath, backup, overwrite: false);
                Data = new AppData();
            }
        }

        EnsureDefaults();
        await SaveAsync(cancellationToken);
    }

    public ProviderSettings GetProviderSettings(AIProvider provider)
    {
        var key = provider.ToString();
        if (!Data.ProviderSettings.TryGetValue(key, out var settings))
        {
            var definition = ProviderCatalog.Get(provider);
            settings = new ProviderSettings { ApiUrl = definition.DefaultUrl, Model = definition.DefaultModel };
            Data.ProviderSettings[key] = settings;
        }

        return settings;
    }

    public InterviewSessionModel CreateFormalSession()
    {
        var draft = Data.Workspace;
        var scheduled = Data.Preferences.CurrentScheduledInterviewId is { } current
            ? Data.ScheduledInterviews.FirstOrDefault(x => x.Id == current) : null;
        var role = scheduled?.Role ?? draft.Role;
        var title = string.IsNullOrWhiteSpace(role)
            ? $"Interview {DateTime.Now:g}"
            : role.Trim();

        var session = new InterviewSessionModel
        {
            Title = title,
            Role = role,
            Context = scheduled?.JobDescription ?? draft.JobDescription,
            ActiveKnowledgeBaseIds = scheduled?.KnowledgeBaseIds.ToList() ?? draft.ActiveKnowledgeBaseIds.ToList(),
            Kind = "formal",
            ScheduledInterviewId = scheduled?.Id
        };
        Data.Sessions.Insert(0, session);
        ScheduleSave();
        return session;
    }

    public void ScheduleSave(TimeSpan? delay = null)
    {
        Changed?.Invoke();
        lock (_scheduleLock)
        {
            _scheduledSave?.Cancel();
            _scheduledSave?.Dispose();
            _scheduledSave = new CancellationTokenSource();
            var token = _scheduledSave.Token;
            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(delay ?? TimeSpan.FromMilliseconds(350), token);
                    await SaveAsync(token);
                }
                catch (OperationCanceledException)
                {
                }
            }, token);
        }
    }

    public async Task SaveAsync(CancellationToken cancellationToken = default)
    {
        await _saveLock.WaitAsync(cancellationToken);
        try
        {
            Directory.CreateDirectory(DataDirectory);
            var temporaryPath = DataPath + ".tmp";
            await using (var stream = File.Create(temporaryPath))
            {
                await JsonSerializer.SerializeAsync(stream, Data, JsonOptions, cancellationToken);
            }

            File.Move(temporaryPath, DataPath, overwrite: true);
        }
        finally
        {
            _saveLock.Release();
        }
    }

    public async Task ChangeDataDirectoryAsync(string directory, CancellationToken cancellationToken = default)
    {
        var target = Path.GetFullPath(directory);
        if (string.Equals(target.TrimEnd(Path.DirectorySeparatorChar), DataDirectory.TrimEnd(Path.DirectorySeparatorChar), StringComparison.OrdinalIgnoreCase)) return;
        Directory.CreateDirectory(target);
        // Imported PDF copies (the source editor's preview) move with the data, like the JSON itself: copy them
        // and point their entries at the new folder before the data is saved and copied.
        MoveImportedPdfReferences(Path.Combine(DataDirectory, "ImportedPDFs"), Path.Combine(target, "ImportedPDFs"));
        await SaveAsync(cancellationToken);
        var newDataPath = Path.Combine(target, "interview-assistant.json");
        File.Copy(DataPath, newDataPath, overwrite: true);
        Directory.CreateDirectory(Path.GetDirectoryName(StoragePointerPath)!);
        await File.WriteAllTextAsync(StoragePointerPath, target, cancellationToken);
        var previousDirectory = DataDirectory;
        DataDirectory = target;
        DataPath = newDataPath;
        DataDirectoryChanged?.Invoke(previousDirectory, target);
        Changed?.Invoke();
    }

    private void EnsureDefaults()
    {
        Data.SchemaVersion = 2;
        Data.ScheduledInterviews ??= [];
        Data.Sessions ??= [];
        Data.KnowledgeBases ??= [];
        Data.Workspace ??= new WorkspaceDraft();
        Data.Preferences ??= new AppPreferences();
        if (Data.Preferences.CurrentScheduledInterviewId is { } current && Data.ScheduledInterviews.All(x => x.Id != current))
            Data.Preferences.CurrentScheduledInterviewId = null;
        // The hint was originally introduced as opt-out. Migrate that legacy implicit
        // value once so upgrades also start with the helper closed.
        if (!Data.Preferences.ShortcutHintDefaultOffMigrated)
        {
            Data.Preferences.ShowShortcutHintDuringInterview = false;
            Data.Preferences.ShortcutHintDefaultOffMigrated = true;
        }
        Data.Preferences.PrompterRecentBackgroundColors ??= [];
        Data.Preferences.PrompterRecentFontColors ??= [];
        if (string.IsNullOrWhiteSpace(Data.Preferences.PrompterFontColor))
            Data.Preferences.PrompterFontColor = "#FFFFFF";
        foreach (var provider in ProviderCatalog.All)
        {
            _ = GetProviderSettings(provider.Provider);
        }

        Data.Workspace.ActiveKnowledgeBaseIds.RemoveWhere(id => Data.KnowledgeBases.All(item => item.Id != id));
    }
}
