using System.IO;
using System.Windows.Threading;
using InterviewAssistant.Models;
using InterviewAssistant.Rag;

namespace InterviewAssistant.Services;

/// <summary>
/// Connects the local RAG index to the app's data: creates it in the data folder, re-syncs it (debounced) after
/// knowledge-base changes, and recreates it when the storage folder changes. The knowledge-base JSON stays the
/// single source of truth; the index only reads snapshots of it.
/// </summary>
public sealed class KnowledgeIndexHost
{
    private AppDataStore? _store;
    private DispatcherTimer? _debounce;
    private string _lastFingerprint = "";

    public KnowledgeIndexCoordinator? Coordinator { get; private set; }
    public event Action<RagIndexStatus>? StatusChanged;

    /// <summary>Folders searched for model_quantized.onnx + tokenizer.json (bundled with the app first).</summary>
    public static IReadOnlyList<string> ModelDirectories(string dataDirectory) =>
    [
        Environment.GetEnvironmentVariable("INTERVIEW_ASSISTANT_RAG_MODEL_DIR") ?? "",
        Path.Combine(AppContext.BaseDirectory, "LocalRAG", "model"),
        Path.Combine(dataDirectory, "LocalRAG", "model")
    ];

    public void Attach(AppDataStore store)
    {
        if (ModelDirectories(store.DataDirectory).Any(LocalEmbeddingService.FilesExist))
            DesktopRuntime.EnsureAvailable();
        _store = store;
        _debounce = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(1200) };
        _debounce.Tick += (_, _) => { _debounce.Stop(); SyncNow(); };
        store.Changed += () => { _debounce.Stop(); _debounce.Start(); };
        store.DataReset += Recreate;
        store.DataDirectoryChanged += (previous, current) => _ = MoveToDataDirectoryAsync(previous, current);
        Recreate();
    }

    /// <summary>
    /// The index lives in the data folder, so it follows the folder when the user changes it: the old index is
    /// closed (SQLite files cannot be copied safely while open), its files and any model stored there are copied
    /// to the new folder, and the index reopens there. If copying fails the new index is simply rebuilt from
    /// the knowledge bases. Until it reopens, retrieval falls back to keyword search.
    /// </summary>
    private async Task MoveToDataDirectoryAsync(string previousDirectory, string newDirectory)
    {
        var previous = Coordinator;
        if (previous is not null)
        {
            previous.StatusChanged -= OnStatusChanged;
            try { await Task.Run(previous.Dispose); } catch (Exception) { }
        }
        try { await Task.Run(() => CopyDirectory(Path.Combine(previousDirectory, "LocalRAG"), Path.Combine(newDirectory, "LocalRAG"))); }
        catch (Exception) { }
        // The folder may have been changed again meanwhile; that change reopens the index itself.
        if (_store is null || !string.Equals(_store.DataDirectory, newDirectory, StringComparison.OrdinalIgnoreCase)) return;
        Recreate();
    }

    /// <summary>Copies every file that the target does not have yet (an index already there is kept: the
    /// coordinator re-syncs it by content hash anyway).</summary>
    internal static void CopyDirectory(string source, string target)
    {
        if (!Directory.Exists(source)) return;
        if (string.Equals(Path.GetFullPath(source).TrimEnd(Path.DirectorySeparatorChar), Path.GetFullPath(target).TrimEnd(Path.DirectorySeparatorChar), StringComparison.OrdinalIgnoreCase)) return;
        // The SQLite index and its -wal/-shm companions belong together: never mix the files of two indexes.
        var keepTargetIndex = File.Exists(Path.Combine(target, LocalVectorIndex.FileName));
        foreach (var file in Directory.EnumerateFiles(source, "*", SearchOption.AllDirectories))
        {
            var relative = Path.GetRelativePath(source, file);
            if (keepTargetIndex && relative.StartsWith(LocalVectorIndex.FileName, StringComparison.OrdinalIgnoreCase)) continue;
            var destination = Path.Combine(target, relative);
            if (File.Exists(destination)) continue;
            Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
            File.Copy(file, destination);
        }
    }

    private void Recreate()
    {
        if (_store is null) return;
        var previous = Coordinator;
        if (previous is not null) previous.StatusChanged -= OnStatusChanged;
        var coordinator = new KnowledgeIndexCoordinator(Path.Combine(_store.DataDirectory, "LocalRAG"), ModelDirectories(_store.DataDirectory));
        coordinator.StatusChanged += OnStatusChanged;
        Coordinator = coordinator;
        _lastFingerprint = "";
        if (previous is not null) Task.Run(previous.Dispose);
        _ = coordinator.StartAsync();
        SyncNow();
    }

    private void OnStatusChanged(RagIndexStatus status) => StatusChanged?.Invoke(status);

    /// <summary>Snapshots the knowledge bases (on the UI thread) and queues an incremental sync when anything relevant changed.</summary>
    public void SyncNow(bool rebuild = false)
    {
        if (_store is null || Coordinator is null) return;
        var bases = _store.Data.KnowledgeBases;
        var fingerprint = Fingerprint(bases);
        if (!rebuild && fingerprint == _lastFingerprint) return;
        _lastFingerprint = fingerprint;
        var snapshot = KnowledgeContextFormatter.ToRagDocuments(bases);
        if (rebuild) Coordinator.RequestRebuild(snapshot); else Coordinator.RequestSync(snapshot);
    }

    /// <summary>Cheap change detector: the index itself compares full content hashes.</summary>
    private static string Fingerprint(IEnumerable<KnowledgeBaseModel> bases)
    {
        var hash = new HashCode();
        foreach (var kb in bases)
        {
            hash.Add(kb.Id);
            hash.Add(kb.Name);
            foreach (var entry in kb.Entries)
            {
                hash.Add(entry.Id);
                hash.Add(entry.UpdatedAt);
                hash.Add(entry.Title);
                hash.Add(entry.Content?.Length ?? 0);
                hash.Add(entry.Content?.GetHashCode() ?? 0);
                hash.Add(entry.Summary?.GetHashCode() ?? 0);
                hash.Add(entry.Kind);
            }
        }
        return hash.ToHashCode().ToString();
    }
}
