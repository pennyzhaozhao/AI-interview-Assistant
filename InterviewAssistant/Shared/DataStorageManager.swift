import Foundation
import SwiftData

enum DataStorageManager {
    private static let selectedFolderBookmarkKey = "data_storage_folder_bookmark_v1"
    private static let cleanupStorePathKey = "data_storage_cleanup_store_path_v1"
    private static let cleanupFolderBookmarkKey = "data_storage_cleanup_folder_bookmark_v1"
    private static let selectedFolderLayoutVersionKey = "data_storage_folder_layout_version"
    private static let directFolderLayoutVersion = 2
    private static let customDataFolderName = "InterviewAssistantData"
    private static let customStoreName = "InterviewAssistant.store"

    nonisolated(unsafe) private static var activeSecurityScopedURL: URL?

    static var schema: Schema {
        Schema([
            KnowledgeBase.self,
            KnowledgeEntry.self,
            InterviewSession.self,
            ScheduledInterview.self,
            ConversationTurn.self,
            AppSetting.self
        ])
    }

    static func makeModelContainer() throws -> ModelContainer {
        let schema = schema
        let storeURL = try preparedStoreURL()
        let configuration = ModelConfiguration(
            "InterviewAssistant",
            schema: schema,
            url: storeURL,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    static var currentStoreURL: URL {
        if let folder = selectedFolderURL() {
            return selectedStoreURL(in: folder)
        }
        return defaultStoreURL
    }

    static var currentLocationDescription: String {
        currentStoreURL.deletingLastPathComponent().path(percentEncoded: false)
    }

    static var usesCustomLocation: Bool {
        UserDefaults.standard.data(forKey: selectedFolderBookmarkKey) != nil
    }

    @MainActor
    static func migrateData(from sourceContext: ModelContext, to selectedFolder: URL) throws -> StorageSelectionResult {
        let grantedAccess = selectedFolder.startAccessingSecurityScopedResource()
        defer {
            if grantedAccess {
                selectedFolder.stopAccessingSecurityScopedResource()
            }
        }

        let targetStoreURL = directStoreURL(in: selectedFolder)

        if targetStoreURL.standardizedFileURL == currentStoreURL.standardizedFileURL {
            try selectDirectStorageFolder(selectedFolder)
            clearPendingStoreCleanup()
            return .usingExistingData
        }

        if FileManager.default.fileExists(atPath: targetStoreURL.path) {
            let targetSchema = schema
            let targetConfiguration = ModelConfiguration(
                "InterviewAssistant",
                schema: targetSchema,
                url: targetStoreURL,
                cloudKitDatabase: .none
            )
            _ = try ModelContainer(for: targetSchema, configurations: [targetConfiguration])
            try selectDirectStorageFolder(selectedFolder)
            clearPendingStoreCleanup()
            return .usingExistingData
        }

        try sourceContext.save()
        let targetSchema = schema
        let targetConfiguration = ModelConfiguration(
            "InterviewAssistant",
            schema: targetSchema,
            url: targetStoreURL,
            cloudKitDatabase: .none
        )
        let targetContainer: ModelContainer
        do {
            targetContainer = try ModelContainer(for: targetSchema, configurations: [targetConfiguration])
        } catch {
            removeStoreFiles(at: targetStoreURL)
            throw error
        }
        let targetContext = ModelContext(targetContainer)

        for sourceBase in try sourceContext.fetch(FetchDescriptor<KnowledgeBase>()) {
            let targetBase = KnowledgeBase(
                id: sourceBase.id,
                name: sourceBase.name,
                desc: sourceBase.desc,
                createdAt: sourceBase.createdAt,
                updatedAt: sourceBase.updatedAt
            )
            targetBase.skillsData = sourceBase.skillsData
            targetBase.customInstructions = sourceBase.customInstructions
            targetContext.insert(targetBase)
            for sourceEntry in sourceBase.entries {
                let targetEntry = KnowledgeEntry(
                    id: sourceEntry.id,
                    title: sourceEntry.title,
                    content: sourceEntry.content,
                    source: sourceEntry.source,
                    createdAt: sourceEntry.createdAt,
                    updatedAt: sourceEntry.updatedAt,
                    isEnabled: sourceEntry.isEnabled,
                    knowledgeBase: targetBase
                )
                targetEntry.kindRaw = sourceEntry.kindRaw
                targetEntry.summary = sourceEntry.summary
                targetEntry.meta = sourceEntry.meta
                targetContext.insert(targetEntry)
            }
        }

        for sourceSession in try sourceContext.fetch(FetchDescriptor<InterviewSession>()) {
            let targetSession = InterviewSession(
                id: sourceSession.id,
                title: sourceSession.title,
                role: sourceSession.role,
                context: sourceSession.context,
                activeKBIds: sourceSession.activeKBIds,
                kind: sourceSession.kind,
                overallScore: sourceSession.overallScore,
                summaryFeedback: sourceSession.summaryFeedback,
                strengthsText: sourceSession.strengthsText,
                improvementsText: sourceSession.improvementsText,
                startedAt: sourceSession.startedAt,
                endedAt: sourceSession.endedAt,
                updatedAt: sourceSession.updatedAt,
                scheduledInterviewId: sourceSession.scheduledInterviewId
            )
            targetContext.insert(targetSession)
            for sourceTurn in sourceSession.turns {
                let targetTurn = ConversationTurn(
                    id: sourceTurn.id,
                    question: sourceTurn.question,
                    answer: sourceTurn.answer,
                    category: sourceTurn.category,
                    feedback: sourceTurn.feedback,
                    suggestedAnswer: sourceTurn.suggestedAnswer,
                    score: sourceTurn.score,
                    screenshotData: sourceTurn.screenshotData,
                    createdAt: sourceTurn.createdAt,
                    session: targetSession
                )
                targetContext.insert(targetTurn)
            }
        }

        for source in try sourceContext.fetch(FetchDescriptor<ScheduledInterview>()) {
            targetContext.insert(ScheduledInterview(id: source.id, company: source.company, role: source.role,
                round: source.round, startAt: source.startAt, durationMinutes: source.durationMinutes,
                mode: source.mode, location: source.location, status: source.status,
                knowledgeBaseIds: source.knowledgeBaseIds, jobDescription: source.jobDescription,
                companyInfo: source.companyInfo, notes: source.notes,
                calendarSyncEnabled: source.calendarSyncEnabled, calendarEventId: source.calendarEventId,
                createdBy: ScheduledInterviewCreator(rawValue: source.createdByRaw) ?? .user,
                createdAt: source.createdAt, updatedAt: source.updatedAt))
        }

        for sourceSetting in try sourceContext.fetch(FetchDescriptor<AppSetting>()) {
            targetContext.insert(AppSetting(key: sourceSetting.key, value: sourceSetting.value))
        }
        do {
            try targetContext.save()
        } catch {
            removeStoreFiles(at: targetStoreURL)
            throw error
        }

        let defaults = UserDefaults.standard
        defaults.set(currentStoreURL.path(percentEncoded: false), forKey: cleanupStorePathKey)
        defaults.set(defaults.data(forKey: selectedFolderBookmarkKey), forKey: cleanupFolderBookmarkKey)
        try selectDirectStorageFolder(selectedFolder)
        return .copiedCurrentData
    }

    @MainActor
    static func deleteUserContent(in context: ModelContext) throws {
        for interview in try context.fetch(FetchDescriptor<ScheduledInterview>()) { context.delete(interview) }
        for session in try context.fetch(FetchDescriptor<InterviewSession>()) {
            context.delete(session)
        }
        let knowledgeBases = try context.fetch(FetchDescriptor<KnowledgeBase>())
        let sources = knowledgeBases.flatMap { $0.entries.map(\.source) }
        for knowledgeBase in knowledgeBases {
            context.delete(knowledgeBase)
        }
        try context.save()
        ImportedMaterialFiles.release(sources: sources, in: context)
    }

    private static func preparedStoreURL() throws -> URL {
        guard let selectedFolder = selectedFolderURL() else {
            return defaultStoreURL
        }
        let storeURL = selectedStoreURL(in: selectedFolder)
        try FileManager.default.createDirectory(
            at: storeURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        cleanupPreviousStoreIfNeeded(replacementStoreURL: storeURL)
        return storeURL
    }

    private static func selectedFolderURL() -> URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: selectedFolderBookmarkKey) else {
            return nil
        }
        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmark,
                options: bookmarkResolutionOptions,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            if url.startAccessingSecurityScopedResource() {
                activeSecurityScopedURL = url
            }
            if isStale, let refreshed = try? bookmarkData(for: url) {
                UserDefaults.standard.set(refreshed, forKey: selectedFolderBookmarkKey)
            }
            return url
        } catch {
            return nil
        }
    }

    private static func selectedStoreURL(in selectedFolder: URL) -> URL {
        if UserDefaults.standard.integer(forKey: selectedFolderLayoutVersionKey) >= directFolderLayoutVersion {
            return directStoreURL(in: selectedFolder)
        }
        return selectedFolder
            .appendingPathComponent(customDataFolderName, isDirectory: true)
            .appendingPathComponent(customStoreName, isDirectory: false)
    }

    private static func directStoreURL(in selectedFolder: URL) -> URL {
        selectedFolder.appendingPathComponent(customStoreName, isDirectory: false)
    }

    private static func selectDirectStorageFolder(_ selectedFolder: URL) throws {
        let defaults = UserDefaults.standard
        defaults.set(try bookmarkData(for: selectedFolder), forKey: selectedFolderBookmarkKey)
        defaults.set(directFolderLayoutVersion, forKey: selectedFolderLayoutVersionKey)
    }

    private static func clearPendingStoreCleanup() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: cleanupStorePathKey)
        defaults.removeObject(forKey: cleanupFolderBookmarkKey)
    }

    private static var defaultStoreURL: URL {
        ModelConfiguration(schema: schema, isStoredInMemoryOnly: false).url
    }

    private static func cleanupPreviousStoreIfNeeded(replacementStoreURL: URL) {
        let defaults = UserDefaults.standard
        guard
            FileManager.default.fileExists(atPath: replacementStoreURL.path),
            let oldPath = defaults.string(forKey: cleanupStorePathKey)
        else { return }

        var cleanupScopedURL: URL?
        if let bookmark = defaults.data(forKey: cleanupFolderBookmarkKey) {
            var stale = false
            cleanupScopedURL = try? URL(
                resolvingBookmarkData: bookmark,
                options: bookmarkResolutionOptions,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
            _ = cleanupScopedURL?.startAccessingSecurityScopedResource()
        }
        defer { cleanupScopedURL?.stopAccessingSecurityScopedResource() }

        let oldStoreURL = URL(fileURLWithPath: oldPath)
        guard oldStoreURL.standardizedFileURL != replacementStoreURL.standardizedFileURL else { return }
        // The local RAG index (and a model stored with it) lives next to the store: it follows the data to the
        // new folder instead of being rebuilt there and left behind in the old one. This runs at launch, before
        // the index is opened, so the SQLite files are closed while they are copied.
        moveLocalRAGFolder(from: oldStoreURL.deletingLastPathComponent(), to: replacementStoreURL.deletingLastPathComponent())
        removeStoreFiles(at: oldStoreURL)
        defaults.removeObject(forKey: cleanupStorePathKey)
        defaults.removeObject(forKey: cleanupFolderBookmarkKey)
    }

    /// Copies `<old>/LocalRAG` into `<new>/LocalRAG` (files the target already has are kept; an index already
    /// there is never mixed with the old one's -wal/-shm files), then removes the old folder if everything copied.
    static func moveLocalRAGFolder(from oldFolder: URL, to newFolder: URL) {
        let manager = FileManager.default
        let source = oldFolder.appendingPathComponent("LocalRAG", isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let target = newFolder.appendingPathComponent("LocalRAG", isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        guard source.path != target.path, manager.fileExists(atPath: source.path),
              let enumerator = manager.enumerator(at: source, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        let keepTargetIndex = manager.fileExists(atPath: target.appendingPathComponent(LocalVectorIndex.fileName).path)
        var copiedEverything = true
        for case let file as URL in enumerator {
            if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            let path = file.resolvingSymlinksInPath().standardizedFileURL.path
            guard path.hasPrefix(source.path + "/") else { copiedEverything = false; continue }
            let relative = String(path.dropFirst(source.path.count + 1))
            if keepTargetIndex && relative.hasPrefix(LocalVectorIndex.fileName) { continue }
            let destination = target.appendingPathComponent(relative)
            if manager.fileExists(atPath: destination.path) { continue }
            do {
                try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: file, to: destination)
            } catch {
                copiedEverything = false
            }
        }
        if copiedEverything { try? manager.removeItem(at: source) }
    }

    private static func removeStoreFiles(at storeURL: URL) {
        let manager = FileManager.default
        let parent = storeURL.deletingLastPathComponent()
        let stem = storeURL.deletingPathExtension().lastPathComponent
        let candidates = [
            storeURL,
            URL(fileURLWithPath: storeURL.path + "-shm"),
            URL(fileURLWithPath: storeURL.path + "-wal"),
            parent.appendingPathComponent(".\(stem)_SUPPORT", isDirectory: true),
            parent.appendingPathComponent("\(stem)_SUPPORT", isDirectory: true),
            parent.appendingPathComponent("\(storeURL.lastPathComponent)_SUPPORT", isDirectory: true)
        ]
        for url in candidates where manager.fileExists(atPath: url.path) {
            try? manager.removeItem(at: url)
        }
    }

    private static func bookmarkData(for url: URL) throws -> Data {
        #if os(macOS)
        return try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    private static var bookmarkResolutionOptions: URL.BookmarkResolutionOptions {
        #if os(macOS)
        return .withSecurityScope
        #else
        return []
        #endif
    }
}

enum StorageSelectionResult {
    case copiedCurrentData
    case usingExistingData
}

/// The app's own copies of imported PDFs (shown in the source editor's PDF preview). A copy is deleted once no
/// knowledge entry refers to it any more; before, every copy stayed on disk forever.
enum ImportedMaterialFiles {
    static func directory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = base.appending(path: "ImportedPDFs")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// The copy an entry source refers to ("pdf:<path>", or "file:<path>" written by earlier versions), but only
    /// when it lies directly inside the imported-files folder, so a source can never delete anything else.
    static func storedPath(of source: String) -> String? {
        let path: Substring
        if source.hasPrefix("pdf:") {
            path = source.dropFirst(4)
        } else if source.hasPrefix("file:") {
            path = source.dropFirst(5)
        } else {
            return nil
        }
        guard path.hasPrefix("/"), let folder = try? directory() else { return nil }
        let url = URL(fileURLWithPath: String(path)).standardizedFileURL
        guard url.deletingLastPathComponent().path == folder.standardizedFileURL.path else { return nil }
        return url.path
    }

    /// Deletes the copies referenced by `sources` (entries that were just removed and saved) that no remaining
    /// entry still uses; "Copy to another knowledge base" makes entries share one file.
    @MainActor
    static func release(sources: [String], in context: ModelContext) {
        let candidates = Set(sources.compactMap(storedPath(of:)))
        guard !candidates.isEmpty, let entries = try? context.fetch(FetchDescriptor<KnowledgeEntry>()) else { return }
        let stillUsed = Set(entries.compactMap { storedPath(of: $0.source) })
        for path in candidates.subtracting(stillUsed) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}
