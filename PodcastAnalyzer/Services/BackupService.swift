import Foundation
import Observation
import SwiftData
import OSLog

@Observable
@MainActor
final class BackupService {
    static let shared = BackupService()

    var isExporting = false
    var isImporting = false
    var progress: Double = 0
    var status: String = ""
    var lastError: String?
    var lastSummary: ImportSummary?
    var showProgressSheet = false

    @ObservationIgnored
    private var modelContext: ModelContext?

    @ObservationIgnored
    private let logger = Logger(subsystem: "com.podcast.analyzer", category: "Backup")

    private init() {}

    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    // MARK: - Export

    enum BackupError: Error {
        case noContext
        case unsupportedVersion(Int)
        case decodeFailed

        /// Not `LocalizedError`: its requirement is nonisolated, and the in-app
        /// language is read on the main actor.
        @MainActor var message: String {
            switch self {
            case .noContext: String.appLocalized("Backup service is not connected to the database.")
            case .unsupportedVersion(let version):
                String(format: String.appLocalized("This backup was made by a newer app version (v%lld)."), version)
            case .decodeFailed: String.appLocalized("The selected file is not a valid PodcastAnalyzer backup.")
            }
        }
    }

    func exportBackup() async throws -> URL {
        guard let ctx = modelContext else { throw BackupError.noContext }

        isExporting = true
        progress = 0
        status = String.appLocalized("Gathering library…")
        defer { isExporting = false }

        let podcastModels = (try? ctx.fetch(FetchDescriptor<PodcastInfoModel>())) ?? []
        let episodeModels = (try? ctx.fetch(FetchDescriptor<EpisodeDownloadModel>())) ?? []
        let queueModels = (try? ctx.fetch(
            FetchDescriptor<QueueItemModel>(sortBy: [SortDescriptor(\.position)])
        )) ?? []
        let analysisModels = (try? ctx.fetch(FetchDescriptor<EpisodeAIAnalysis>())) ?? []

        progress = 0.5
        status = String.appLocalized("Encoding…")

        let archive = BackupArchive(
            version: BackupArchive.currentVersion,
            exportedAt: Date(),
            appVersion: Bundle.main.shortVersion,
            build: Bundle.main.buildNumber,
            podcasts: podcastModels.map(BackupPodcast.init(from:)),
            episodes: episodeModels.map(BackupEpisode.init(from:)),
            queue: queueModels.map(BackupQueueItem.init(from:)),
            aiAnalyses: analysisModels.map(BackupAIAnalysis.init(from:)),
            settings: BackupSettings.snapshotSafe(),
            aiFormatHints: AISettingsManager.shared.allFormatHints
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(archive)

        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("podcast-backup-\(stamp).json")
        try data.write(to: url, options: .atomic)

        progress = 1
        status = String.appLocalized("Export ready")
        logger.info("Wrote backup with \(archive.podcasts.count) podcasts, \(archive.episodes.count) episodes, \(archive.queue.count) queue items.")
        return url
    }

    // MARK: - Import

    struct ImportSummary: Sendable {
        var podcastsAdded: Int = 0
        var podcastsMerged: Int = 0
        var podcastsFailed: Int = 0
        var episodesInserted: Int = 0
        var episodesUpdated: Int = 0
        var queueAdded: Int = 0
        var analysesUpserted: Int = 0
        var settingsApplied: Int = 0
        var formatHintsRestored: Int = 0
        var warnings: [String] = []
    }

    /// Decodes the archive at `url`; sets `lastError` and returns nil on failure.
    private func decodeArchive(at url: URL) -> BackupArchive? {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(BackupArchive.self, from: data)
        } catch {
            logger.error("Backup decode failed: \(error.localizedDescription, privacy: .public)")
            lastError = BackupError.decodeFailed.message
            return nil
        }
    }

    /// Step 1 of a restore: subscribe via PodcastImportManager (de-dupes by
    /// rssUrl/title, fetches RSS only when the podcast is unknown).
    private func importSubscriptions(_ rssURLs: [String], in ctx: ModelContext, summary: inout ImportSummary) async {
        status = String.appLocalized("Importing podcasts…")
        progress = 0.05
        PodcastImportManager.shared.setModelContext(ctx)
        await PodcastImportManager.shared.importPodcasts(from: rssURLs)
        if let results = PodcastImportManager.shared.importResults {
            summary.podcastsAdded = results.successful
            summary.podcastsMerged = results.skipped
            summary.podcastsFailed = results.failed
            if !results.failedPodcasts.isEmpty {
                summary.warnings.append(String(
                    format: String.appLocalized("Could not subscribe to: %@"),
                    results.failedPodcasts.formatted(.list(type: .and))))
            }
        }
        // Tell the import sheet PodcastImportManager owns to dismiss itself,
        // since this restore flow drives its own progress sheet.
        PodcastImportManager.shared.dismissImportSheet()
    }

    func importBackup(from url: URL) async {
        guard let ctx = modelContext else {
            lastError = BackupError.noContext.message
            return
        }

        isImporting = true
        showProgressSheet = true
        progress = 0
        status = String.appLocalized("Reading file…")
        lastError = nil
        lastSummary = nil
        defer { isImporting = false }

        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        guard let archive = decodeArchive(at: url) else { return }

        guard archive.version <= BackupArchive.currentVersion else {
            lastError = BackupError.unsupportedVersion(archive.version).message
            return
        }

        var summary = ImportSummary()

        // 1. Subscriptions — reuse PodcastImportManager (de-dupes by rssUrl/title,
        //    fetches RSS only when the podcast is unknown).
        let subscribedPodcasts = archive.podcasts.filter(\.isSubscribed)
        let rssURLs = subscribedPodcasts.map(\.rssUrl)
        if !rssURLs.isEmpty {
            await importSubscriptions(rssURLs, in: ctx, summary: &summary)
        }

        // 2. Per-podcast settings — apply to the rows that now exist.
        status = String.appLocalized("Applying podcast settings…")
        progress = 0.45
        for bp in subscribedPodcasts {
            applyPodcastSettings(bp, in: ctx, warnings: &summary.warnings)
        }

        // 3. Episodes — smart merge by composite id "{podcastTitle}\u{1F}{episodeTitle}".
        status = String.appLocalized("Restoring episodes…")
        let totalEpisodes = max(archive.episodes.count, 1)
        for (i, be) in archive.episodes.enumerated() {
            // Hold progress between 0.55 and 0.85 for the episode pass.
            progress = 0.55 + 0.30 * Double(i) / Double(totalEpisodes)
            upsertEpisode(be, in: ctx, summary: &summary)
        }

        // 4. Queue — add to what is already there.
        status = String.appLocalized("Restoring queue…")
        progress = 0.88
        let audio = AudioManager.shared
        let queued = audio.queuedEpisodes
        let restored = appendQueue(
            archive.queue, to: queued, playingID: audio.currentEpisode?.id,
            limit: audio.maxQueueSize - (audio.queue.count - queued.count), in: ctx, summary: &summary)
        audio.queue += restored.dropFirst(queued.count).map(QueueItem.episode)
        // Supersedes a debounced write of the queue as it was before the restore.
        PlaybackStateCoordinator.shared?.saveQueue(audio.queue)

        // 5. AI analyses & quick tags — upsert by (episodeTitle, podcastTitle) /
        //    (episodeAudioURL, episodeTitle).
        status = String.appLocalized("Restoring AI analyses…")
        progress = 0.93
        for ba in archive.aiAnalyses {
            upsertAIAnalysis(ba, in: ctx, summary: &summary)
        }

        // 5b. Per-podcast AI "Show Format" hints — restore via existing setter (overwrites on conflict).
        for (podcastTitle, hint) in archive.aiFormatHints {
            AISettingsManager.shared.saveFormatHint(hint, for: podcastTitle)
            summary.formatHintsRestored += 1
        }

        // 6. Settings safelist — write through.
        status = String.appLocalized("Applying settings…")
        progress = 0.97
        for (key, value) in archive.settings.values where BackupSettingsSafelist.isAllowed(key) {
            value.write(to: UserDefaults.standard, key: key)
            summary.settingsApplied += 1
        }

        do {
            try ctx.save()
        } catch {
            summary.warnings.append(String(
                format: String.appLocalized("Save failed: %@"), error.localizedDescription))
            logger.error("Restore save failed: \(error.localizedDescription, privacy: .public)")
        }

        progress = 1
        status = String.appLocalized("Restore complete")
        lastSummary = summary
        logger.info("Restore done: +\(summary.podcastsAdded) podcasts, \(summary.episodesInserted)/\(summary.episodesUpdated) episodes new/updated, \(summary.queueAdded) queue, \(summary.warnings.count) warnings.")
    }

    // MARK: - Per-section helpers

    func applyPodcastSettings(
        _ bp: BackupPodcast,
        in ctx: ModelContext,
        warnings: inout [String]
    ) {
        let rss = bp.rssUrl
        var model = try? ctx.fetch(
            FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.rssUrl == rss })
        ).first

        if model == nil {
            let title = bp.title
            model = try? ctx.fetch(
                FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.title == title })
            ).first
            if model != nil {
                logger.info("Matched '\(bp.title)' by title fallback (RSS URL changed)")
            }
        }

        guard let podcastModel = model else {
            warnings.append(String(
                format: String.appLocalized("Skipping settings for “%@” — podcast not in library."), bp.title))
            return
        }

        podcastModel.autoTranscribeNewEpisodes = bp.autoTranscribeNewEpisodes
        if let policy = bp.autoDownloadPolicy { podcastModel.autoDownloadPolicyRaw = policy }
        podcastModel.episodeFilterInclude = bp.episodeFilterInclude
        podcastModel.episodeFilterExclude = bp.episodeFilterExclude
        podcastModel.episodeFilterMinDuration = bp.episodeFilterMinDuration
        if let cadence = bp.detectedCadence, podcastModel.detectedCadence == nil {
            podcastModel.detectedCadence = cadence
        }
        if let speed = bp.playbackSpeedOverride { podcastModel.playbackSpeedOverride = speed }
        if let seconds = bp.skipIntroSeconds { podcastModel.skipIntroSeconds = seconds }
        if let seconds = bp.skipOutroSeconds { podcastModel.skipOutroSeconds = seconds }
        if let skips = bp.skipsMusic { podcastModel.skipsMusic = skips }
        if let setting = bp.autoAddToQueueSetting { podcastModel.autoAddToQueueSetting = setting }
        if let notify = bp.notifyNewEpisodes { podcastModel.notifyNewEpisodes = notify }
        if let oldestFirst = bp.episodesOldestFirst { podcastModel.episodesOldestFirst = oldestFirst }
        if let count = bp.watchEpisodeCount { podcastModel.watchEpisodeCount = count }
        // An empty list in the backup must not wipe one typed here since.
        if let names = bp.hostNames, !names.isEmpty { podcastModel.hostNames = names }
        if let terms = bp.transcriptionTerms, !terms.isEmpty { podcastModel.transcriptionTerms = terms }
        // Preserve the user's original subscribe date when older than the
        // freshly-created model's `dateAdded` (which defaults to Date()).
        if bp.dateAdded < podcastModel.dateAdded {
            podcastModel.dateAdded = bp.dateAdded
        }
    }

    private func upsertEpisode(
        _ be: BackupEpisode,
        in ctx: ModelContext,
        summary: inout ImportSummary
    ) {
        let key = EpisodeKeyUtils.makeKey(podcastTitle: be.podcastTitle, episodeTitle: be.episodeTitle)
        let existing = try? ctx.fetch(
            FetchDescriptor<EpisodeDownloadModel>(predicate: #Predicate { $0.id == key })
        ).first

        guard let episode = existing else {
            let newEpisode = EpisodeDownloadModel(
                episodeTitle: be.episodeTitle,
                podcastTitle: be.podcastTitle,
                audioURL: be.audioURL,
                lastPlaybackPosition: be.lastPlaybackPosition,
                duration: be.duration,
                isCompleted: be.isCompleted,
                lastPlayedDate: be.lastPlayedDate,
                playCount: be.playCount,
                isStarred: be.isStarred,
                notes: be.notes,
                imageURL: be.imageURL,
                pubDate: be.pubDate,
                autoDownloadEnabled: be.autoDownloadEnabled,
                upNextDismissedAt: be.upNextDismissedAt
            )
            ctx.insert(newEpisode)
            summary.episodesInserted += 1
            return
        }

        // Last-played-wins on playback fields.
        let incomingPlayed = be.lastPlayedDate ?? .distantPast
        let existingPlayed = episode.lastPlayedDate ?? .distantPast
        if incomingPlayed >= existingPlayed {
            episode.lastPlaybackPosition = be.lastPlaybackPosition
            if be.duration > 0 { episode.duration = be.duration }
            episode.isCompleted = be.isCompleted
            episode.lastPlayedDate = be.lastPlayedDate
        }
        episode.playCount = max(episode.playCount, be.playCount)
        episode.isStarred = episode.isStarred || be.isStarred
        if episode.notes == nil, let notes = be.notes, !notes.isEmpty { episode.notes = notes }
        if let dismissed = be.upNextDismissedAt {
            episode.upNextDismissedAt = dismissed
        }
        // AntennaPod-style: once auto-download is off, stays off.
        episode.autoDownloadEnabled = episode.autoDownloadEnabled && be.autoDownloadEnabled
        if episode.imageURL == nil, be.imageURL != nil { episode.imageURL = be.imageURL }
        if episode.pubDate == nil, be.pubDate != nil { episode.pubDate = be.pubDate }
        if episode.audioURL.isEmpty, !be.audioURL.isEmpty { episode.audioURL = be.audioURL }
        summary.episodesUpdated += 1
    }

    /// Adds the backup's Up Next after the current one, rewrites the stored
    /// rows to match, and returns the result for the player to hold.
    func appendQueue(
        _ items: [BackupQueueItem],
        to current: [PlaybackEpisode],
        playingID: String?,
        limit: Int,
        in ctx: ModelContext,
        summary: inout ImportSummary
    ) -> [PlaybackEpisode] {
        var queue = current
        var ids = Set(current.map(\.id))
        if let playingID { ids.insert(playingID) }
        for bq in items.sorted(by: { $0.position < $1.position })
        where queue.count < limit && ids.insert(bq.id).inserted {
            queue.append(PlaybackEpisode(
                id: bq.id,
                title: bq.episodeTitle,
                podcastTitle: bq.podcastTitle,
                audioURL: bq.audioURL,
                imageURL: bq.imageURL,
                episodeDescription: bq.episodeDescription,
                pubDate: bq.pubDate,
                duration: bq.duration,
                guid: bq.guid
            ))
        }

        let existing = (try? ctx.fetch(FetchDescriptor<QueueItemModel>())) ?? []
        for staleItem in existing { ctx.delete(staleItem) }
        for (position, episode) in queue.enumerated() {
            ctx.insert(QueueItemModel(from: episode, position: position))
        }
        summary.queueAdded = queue.count - current.count
        return queue
    }

    func upsertAIAnalysis(
        _ ba: BackupAIAnalysis,
        in ctx: ModelContext,
        summary: inout ImportSummary
    ) {
        let title = ba.episodeTitle
        let podcast = ba.podcastTitle
        let existing = try? ctx.fetch(FetchDescriptor<EpisodeAIAnalysis>(
            predicate: #Predicate { $0.episodeTitle == title && $0.podcastTitle == podcast }
        )).first

        guard let analysis = existing else {
            let newAnalysis = EpisodeAIAnalysis(
                episodeAudioURL: ba.episodeAudioURL,
                episodeTitle: ba.episodeTitle,
                podcastTitle: ba.podcastTitle
            )
            newAnalysis.analysisJSON = ba.analysisJSON
            newAnalysis.rawResponse = ba.rawResponse
            newAnalysis.qaHistoryJSON = ba.qaHistoryJSON
            newAnalysis.provider = ba.provider
            newAnalysis.model = ba.model
            newAnalysis.generatedAt = ba.generatedAt
            newAnalysis.createdAt = ba.createdAt
            newAnalysis.updatedAt = ba.updatedAt
            ctx.insert(newAnalysis)
            summary.analysesUpserted += 1
            return
        }

        if ba.updatedAt > analysis.updatedAt {
            analysis.analysisJSON = ba.analysisJSON
            analysis.rawResponse = ba.rawResponse
            analysis.qaHistoryJSON = ba.qaHistoryJSON
            analysis.provider = ba.provider
            analysis.model = ba.model
            analysis.generatedAt = ba.generatedAt
            analysis.updatedAt = ba.updatedAt
            summary.analysesUpserted += 1
        }
    }

    func dismissProgressSheet() {
        showProgressSheet = false
        Task {
            try? await Task.sleep(for: .seconds(0.5))
            lastSummary = nil
            lastError = nil
        }
    }
}

// MARK: - DTO ⇄ Model bridges

extension BackupPodcast {
    init(from model: PodcastInfoModel) {
        self.rssUrl = model.rssUrl
        self.title = model.title
        self.imageURL = model.imageURL
        self.language = model.feedLanguage
        self.podcastDescription = model.feedDescription
        self.dateAdded = model.dateAdded
        self.isSubscribed = model.isSubscribed
        self.autoTranscribeNewEpisodes = model.autoTranscribeNewEpisodes
        self.autoDownloadPolicy = model.autoDownloadPolicyRaw
        self.episodeFilterInclude = model.episodeFilterInclude
        self.episodeFilterExclude = model.episodeFilterExclude
        self.episodeFilterMinDuration = model.episodeFilterMinDuration
        self.detectedCadence = model.detectedCadence
        self.playbackSpeedOverride = model.playbackSpeedOverride
        self.skipIntroSeconds = model.skipIntroSeconds
        self.skipOutroSeconds = model.skipOutroSeconds
        self.skipsMusic = model.skipsMusic
        self.autoAddToQueueSetting = model.autoAddToQueueSetting
        self.notifyNewEpisodes = model.notifyNewEpisodes
        self.episodesOldestFirst = model.episodesOldestFirst
        self.hostNames = model.hostNames
        self.transcriptionTerms = model.transcriptionTerms
        self.watchEpisodeCount = model.watchEpisodeCount
    }
}

extension BackupEpisode {
    init(from model: EpisodeDownloadModel) {
        self.podcastTitle = model.podcastTitle
        self.episodeTitle = model.episodeTitle
        self.audioURL = model.audioURL
        self.imageURL = model.imageURL
        self.pubDate = model.pubDate
        self.duration = model.duration
        self.lastPlaybackPosition = model.lastPlaybackPosition
        self.isCompleted = model.isCompleted
        self.lastPlayedDate = model.lastPlayedDate
        self.playCount = model.playCount
        self.isStarred = model.isStarred
        self.notes = model.notes
        self.upNextDismissedAt = model.upNextDismissedAt
        self.autoDownloadEnabled = model.autoDownloadEnabled
    }
}

extension BackupQueueItem {
    init(from model: QueueItemModel) {
        self.position = model.position
        self.id = model.id
        self.episodeTitle = model.episodeTitle
        self.podcastTitle = model.podcastTitle
        self.audioURL = model.audioURL
        self.imageURL = model.imageURL
        self.episodeDescription = model.episodeDescription
        self.pubDate = model.pubDate
        self.duration = model.duration
        self.guid = model.guid
    }
}

extension BackupAIAnalysis {
    init(from model: EpisodeAIAnalysis) {
        self.episodeAudioURL = model.episodeAudioURL
        self.episodeTitle = model.episodeTitle
        self.podcastTitle = model.podcastTitle
        self.analysisJSON = model.analysisJSON
        self.rawResponse = model.rawResponse
        self.qaHistoryJSON = model.qaHistoryJSON
        self.provider = model.provider
        self.model = model.model
        self.generatedAt = model.generatedAt
        self.createdAt = model.createdAt
        self.updatedAt = model.updatedAt
    }
}

extension BackupSettings {
    /// Read every safelisted UserDefaults key, drop entries the deny list rejects.
    static func snapshotSafe() -> BackupSettings {
        let defaults = UserDefaults.standard
        var out: [String: BackupSettingValue] = [:]
        for key in BackupSettingsSafelist.keys where BackupSettingsSafelist.isAllowed(key) {
            guard let raw = defaults.object(forKey: key) else { continue }
            if let typed = BackupSettingValue.from(raw) {
                out[key] = typed
            }
        }
        return BackupSettings(values: out)
    }
}

// MARK: - Bundle convenience

private extension Bundle {
    var shortVersion: String {
        (object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
    }
    var buildNumber: String {
        (object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "unknown"
    }
}
