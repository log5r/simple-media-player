import AVFoundation
import CoreMedia
import Foundation
import SwiftData
import UniformTypeIdentifiers

struct BulkMetadataEditFailure: Identifiable, Sendable {
    let id = UUID()
    let fileName: String
    let message: String
}

struct BulkMetadataEditResult: Sendable {
    var updatedCount: Int
    var failures: [BulkMetadataEditFailure]
    /// Items left untouched because the request was cancelled before they were written.
    var unprocessedCount = 0
    var needsRecovery = false

    var failedCount: Int {
        failures.count
    }
}

struct BulkMetadataEditProgress: Equatable, Sendable {
    /// Items that finished, whether updated or failed.
    let completedCount: Int
    let totalCount: Int
}

@MainActor
@Observable
final class LibraryService {
    @ObservationIgnored nonisolated private let mediaDirectoryOverride: URL?
    @ObservationIgnored nonisolated let temporaryDirectoryURL: URL
    @ObservationIgnored let artworkProcessor: ArtworkProcessor
    @ObservationIgnored let artworkLoader: LibraryArtworkLoader
    @ObservationIgnored let videoThumbnails = VideoThumbnailLoader()
    @ObservationIgnored let lyricsReader: EmbeddedLyricsReader
    @ObservationIgnored let musicMetadataProvider: MusicLibraryMetadataProvider
    @ObservationIgnored let editabilityChecker: EmbeddedMetadataEditabilityChecker
    @ObservationIgnored nonisolated let resolveBookmark: @Sendable (Data, URL) -> URL
    @ObservationIgnored nonisolated let removalJournal: PendingFileRemovalJournal
    /// Identifies this library in the removal journal without its absolute path, which iOS can change when it
    /// moves the app's container during an update.
    @ObservationIgnored nonisolated let libraryID: String
    @ObservationIgnored nonisolated let importFileOperations: ImportFileOperations
    @ObservationIgnored let saveContext: @MainActor (ModelContext) throws -> Void
    @ObservationIgnored let beforeMetadataWrite: @Sendable (URL) async throws -> Void
    @ObservationIgnored let metadataWriter: @Sendable (MediaMetadataEditDraft, URL) throws -> Void
    @ObservationIgnored let beforeImportRegistration: @MainActor (URL) async -> Void
    @ObservationIgnored let importRequestStarted: @MainActor () -> Void
    /// Shared by every export plan, so resolutions left running by a cancelled plan still count.
    @ObservationIgnored nonisolated let exportPlanLimiter = FileSystemWorkLimiter(limit: exportPlanConcurrency)
    /// Shared by Music import pre-checks, so probes abandoned by cancelled preparations still count.
    @ObservationIgnored nonisolated let musicLibraryProbeLimiter = FileSystemWorkLimiter(limit: 2)
    /// Shared by the import's file inspections and bookmarks. Imports handle one file at a time, so this is
    /// the Music pre-check's limit; work left blocked by cancelled imports keeps its slot, so cancel-and-retry
    /// cycles on a stalled file provider cannot pile up blocked workers.
    @ObservationIgnored nonisolated let importFileLimiter = FileSystemWorkLimiter(limit: 2)
    /// Shared by the bookmarks of transformed copies and Music library playback files. A bookmark left blocked by
    /// a cancelled caller keeps its slot until it finishes, so cancel-and-retry cycles cannot pile up blocked
    /// workers. Kept apart from `importFileLimiter` so a stalled import cannot hold up playback.
    @ObservationIgnored nonisolated let managedFileBookmarkLimiter = FileSystemWorkLimiter(limit: 2)
    // Cancelled lookups hold a slot until the worker returns. Leave playback independent of metadata reads.
    @ObservationIgnored let preloadResolutionLimiter = FileSystemWorkLimiter(limit: 1)
    @ObservationIgnored let playbackResolutionLimiter = FileSystemWorkLimiter(limit: 2)
    @ObservationIgnored let metadataResolutionLimiter = FileSystemWorkLimiter(limit: 4)
    @ObservationIgnored var lyricsLoadRequests: [UUID: UUID] = [:]
    @ObservationIgnored var metadataWrites: [UUID: (limiter: FileSystemWorkLimiter, users: Int)] = [:]
    @ObservationIgnored var importTask: (id: UUID, task: Task<MediaImportSummary, Never>)?
    @ObservationIgnored var latestImportInsertion: (batch: UUID, item: MediaItem)?
    /// Deleted items can stay in import snapshots while their files are removed in the background.
    @ObservationIgnored var deletedItemIDs: Set<UUID> = []
    /// The shared player also needs to drop visible imports that could not be committed.
    @ObservationIgnored var onItemsRemoved: ((Set<UUID>) -> Void)?

    var isImporting = false
    var importProgress = 0.0
    var importCompletedFileCount = 0
    var importTotalFileCount = 0
    var currentImportFileName: String?
    var lastImportErrors: [String] = []
    var isExporting = false
    var exportProgress = 0.0
    var exportCompletedFileCount = 0
    var exportTotalFileCount = 0
    var currentExportFileName: String?
    var lastExportErrors: [String] = []
    var exportPlanPreparation: ExportPlanPreparation?
    var musicLibraryPreparation: MusicLibraryPreparation?
    var didReportMusicLibraryAccessFailure = false

    static let compilationKeyNeedles = ["compilation", "cpil", "tcmp", "tcp"]

    init(
        mediaDirectoryURL: URL? = nil,
        temporaryDirectoryURL: URL = FileManager.default.temporaryDirectory,
        artworkProcessor: ArtworkProcessor = ArtworkProcessor(),
        lyricsReader: EmbeddedLyricsReader = EmbeddedLyricsReader(),
        artworkLoader: LibraryArtworkLoader = .shared,
        editabilityChecker: EmbeddedMetadataEditabilityChecker? = nil,
        musicMetadataProvider: MusicLibraryMetadataProvider = MusicLibraryMetadataProvider(),
        resolveBookmark: @escaping @Sendable (Data, URL) -> URL = EmbeddedMetadataEditabilityChecker.resolve,
        removalJournal: PendingFileRemovalJournal = PendingFileRemovalJournal(),
        libraryID: String? = nil,
        importFileOperations: ImportFileOperations = ImportFileOperations(),
        saveContext: @escaping @MainActor (ModelContext) throws -> Void = { try $0.save() },
        beforeMetadataWrite: @escaping @Sendable (URL) async throws -> Void = { _ in },
        metadataWriter: @escaping @Sendable (MediaMetadataEditDraft, URL) throws -> Void
            = LibraryService.writeEmbeddedMetadata,
        beforeImportRegistration: @escaping @MainActor (URL) async -> Void = { _ in },
        importRequestStarted: @escaping @MainActor () -> Void = {}
    ) {
        mediaDirectoryOverride = mediaDirectoryURL
        self.temporaryDirectoryURL = temporaryDirectoryURL
        self.resolveBookmark = resolveBookmark
        self.removalJournal = removalJournal
        // The app's library is fixed; a library in an overriding directory, as in tests, is named by its path.
        self.libraryID = libraryID ?? mediaDirectoryURL.map { "directory:\($0.path)" } ?? "default"
        self.importFileOperations = importFileOperations
        self.saveContext = saveContext
        self.beforeMetadataWrite = beforeMetadataWrite
        self.metadataWriter = metadataWriter
        self.beforeImportRegistration = beforeImportRegistration
        self.importRequestStarted = importRequestStarted
        self.artworkProcessor = artworkProcessor
        self.lyricsReader = lyricsReader
        self.artworkLoader = artworkLoader
        self.editabilityChecker = editabilityChecker ?? EmbeddedMetadataEditabilityChecker(resolve: resolveBookmark)
        self.musicMetadataProvider = musicMetadataProvider
    }
}

extension LibraryService {
    nonisolated func fallbackMediaURL(forFileName fileName: String) -> URL {
        // Without `isDirectory`, Foundation checks the file system to tell whether the path is a directory.
        mediaDirectoryURL().appendingPathComponent(fileName, isDirectory: false)
    }

    nonisolated func mediaDirectoryURL() -> URL {
        if let mediaDirectoryOverride {
            return mediaDirectoryOverride
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return support
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "SimpleMediaPlayer", isDirectory: true)
            .appendingPathComponent("Media", isDirectory: true)
    }

    nonisolated func mediaDirectoryURL(for sourceURL: URL, id: UUID) -> URL {
        mediaDirectoryURL().appendingPathComponent(id.uuidString, isDirectory: false)
            .appendingPathExtension(sourceURL.pathExtension)
    }
}

extension LibraryService: MediaURLResolving {}
