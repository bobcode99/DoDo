//
//  LibraryViewModel.swift
//  PodcastAnalyzer
//
//  ViewModel for Library tab - manages saved, downloaded, and latest episodes
//

import SwiftUI
import Foundation
import SwiftData
import OSLog

#if DEBUG
private let signpostLog = OSLog(subsystem: "com.podcast.analyzer", category: "PointsOfInterest")
#endif

// MARK: - Library ViewModel

@MainActor
@Observable
final class LibraryViewModel {
  var savedEpisodes: [LibraryEpisode] = []
  var downloadedEpisodes: [LibraryEpisode] = []
  var latestEpisodes: [LibraryEpisode] = []
  /// True while `refreshAllPodcasts` checks the feeds.
  var isLoading = false

  /// True once setModelContext has been called and the initial load has been kicked off.
  /// Views can use this to skip redundant refreshes on re-appearance.
  var isLoaded: Bool { modelContext != nil }

  // Search state for subpages
  var savedSearchText: String = ""
  var downloadedSearchText: String = ""
  var latestSearchText: String = ""

  // Filtered arrays based on search text
  var filteredSavedEpisodes: [LibraryEpisode] {
    guard !savedSearchText.isEmpty else { return savedEpisodes }
    let query = savedSearchText
    return savedEpisodes.filter {
      $0.episodeInfo.title.localizedStandardContains(query) ||
      $0.podcastTitle.localizedStandardContains(query)
    }
  }

  var filteredDownloadedEpisodes: [LibraryEpisode] {
    guard !downloadedSearchText.isEmpty else { return downloadedEpisodes }
    let query = downloadedSearchText
    return downloadedEpisodes.filter {
      $0.episodeInfo.title.localizedStandardContains(query) ||
      $0.podcastTitle.localizedStandardContains(query)
    }
  }

  var filteredLatestEpisodes: [LibraryEpisode] {
    guard !latestSearchText.isEmpty else { return latestEpisodes }
    let query = latestSearchText
    return latestEpisodes.filter {
      $0.episodeInfo.title.localizedStandardContains(query) ||
      $0.podcastTitle.localizedStandardContains(query)
    }
  }

  /// Downloads in flight. Follows state changes only; each row's ring polls its
  /// own progress.
  var downloadingEpisodes: [DownloadingEpisode] {
    downloadManager.downloadStates.compactMap { key, state in
      switch state {
      case .downloading, .finishing: break
      default: return nil
      }
      guard let (podcastTitle, episodeTitle) = EpisodeKeyUtils.parseKey(key) else { return nil }
      return DownloadingEpisode(
        id: key,
        episodeTitle: episodeTitle,
        podcastTitle: podcastTitle,
        imageURL: podcastTitleMap[podcastTitle]?.imageURL,
        state: state
      )
    }
    .sorted { $0.id < $1.id }
  }

  /// Podcasts that have downloaded episodes, with download counts
  var podcastsWithDownloads: [DownloadedPodcastGroup] {
    var countByTitle: [String: Int] = [:]
    var imageByTitle: [String: String] = [:]
    for episode in downloadedEpisodes {
      countByTitle[episode.podcastTitle, default: 0] += 1
      if imageByTitle[episode.podcastTitle] == nil, let imageURL = episode.imageURL {
        imageByTitle[episode.podcastTitle] = imageURL
      }
    }

    return countByTitle.map { (title, count) in
      let podcast = podcastTitleMap[title]
      return DownloadedPodcastGroup(
        title: title,
        imageURL: podcast?.imageURL ?? imageByTitle[title],
        podcast: podcast,
        downloadCount: count
      )
    }
    .sorted {
      if $0.downloadCount != $1.downloadCount {
        return $0.downloadCount > $1.downloadCount
      }
      return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
    }
  }

  @ObservationIgnored private let downloadManager = DownloadManager.shared
  private var modelContext: ModelContext?
  private let logger = Logger(subsystem: "com.podcast.analyzer", category: "LibraryViewModel")

  // All podcasts (subscribed + browsed) for episode lookups
  private var allPodcasts: [PodcastInfoModel] = []
  // Cache for O(1) lookups
  private var podcastTitleMap: [String: PodcastInfoModel] = [:]

  /// Newest episode date of each followed show when Latest was last built.
  @ObservationIgnored private var latestBuiltFrom: [UUID: Date]?

  // Flag to prevent redundant disk sync operations
  @ObservationIgnored private var hasSyncedDownloads = false

  nonisolated private static func podcastDedupKey(for podcast: PodcastInfoModel) -> String {
    let rss = podcast.rssUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    if !rss.isEmpty { return "rss:\(rss.lowercased())" }
    return "title:\(podcast.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
  }

  init() {
    observeDownloadCompletions()
    observePlaybackPositionUpdates()
  }

  private func observePlaybackPositionUpdates() {
    Task { [weak self] in
      for await notification in NotificationCenter.default.notifications(named: .playbackPositionDidUpdate) {
        guard let self else { return }
        guard let update = notification.userInfo?["update"] as? PlaybackPositionUpdate else {
          continue
        }
        self.applyPlaybackUpdate(update)
      }
    }
  }

  private func applyPlaybackUpdate(_ update: PlaybackPositionUpdate) {
    let id = EpisodeKeyUtils.makeKey(podcastTitle: update.podcastTitle, episodeTitle: update.episodeTitle)
    // Mirror PlaybackStateCoordinator's completion threshold so the row's
    // replay icon appears as soon as SwiftData would flip it.
    let isCompleted = update.duration > 0 && (update.duration - update.position) < 30

    savedEpisodes = Self.replacingPlayback(in: savedEpisodes, id: id, position: update.position, duration: update.duration, isCompleted: isCompleted)
    downloadedEpisodes = Self.replacingPlayback(in: downloadedEpisodes, id: id, position: update.position, duration: update.duration, isCompleted: isCompleted)
    latestEpisodes = Self.replacingPlayback(in: latestEpisodes, id: id, position: update.position, duration: update.duration, isCompleted: isCompleted)
  }

  /// Returns `episodes` with the matching id replaced by a fresh `LibraryEpisode`
  /// carrying the new playback fields. Returns the input unchanged when no match
  /// is found, so `@Observable` re-renders only fire when something actually changed.
  private static func replacingPlayback(
    in episodes: [LibraryEpisode],
    id: String,
    position: TimeInterval,
    duration: TimeInterval,
    isCompleted: Bool
  ) -> [LibraryEpisode] {
    guard let index = episodes.firstIndex(where: { $0.id == id }) else { return episodes }
    let existing = episodes[index]
    // Skip if nothing material changed — avoids a needless array write.
    if existing.lastPlaybackPosition == position,
       existing.savedDuration == duration,
       existing.isCompleted == isCompleted {
      return episodes
    }
    var copy = episodes
    copy[index] = LibraryEpisode(
      id: existing.id,
      podcastTitle: existing.podcastTitle,
      imageURL: existing.imageURL,
      language: existing.language,
      episodeInfo: existing.episodeInfo,
      isStarred: existing.isStarred,
      isDownloaded: existing.isDownloaded,
      isCompleted: isCompleted,
      lastPlaybackPosition: position,
      savedDuration: duration
    )
    return copy
  }

  private func observeDownloadCompletions() {
    Task { [weak self] in
      for await _ in NotificationCenter.default.notifications(named: .episodeDownloadCompleted) {
        guard let self else { return }
        await self.refreshDownloadedEpisodes()
      }
    }
  }

  /// Starts the first load. Later calls do nothing.
  func setModelContext(_ context: ModelContext) {
    guard modelContext == nil else { return }
    modelContext = context
    Task {
      deduplicatePodcastModels()
      refreshData()
      await syncDownloadedFilesWithSwiftData()
      loadDownloadedEpisodes()
    }
  }

  // MARK: - Refreshing

  /// Reloads every list from the store.
  func refreshData() {
    #if DEBUG
    let signpostID = OSSignpostID(log: signpostLog)
    os_signpost(.begin, log: signpostLog, name: "LibraryViewModel.loadAll", signpostID: signpostID)
    defer { os_signpost(.end, log: signpostLog, name: "LibraryViewModel.loadAll", signpostID: signpostID) }
    #endif

    loadAllPodcasts()
    refreshSavedEpisodes()
    loadDownloadedEpisodes()
    loadLatestEpisodes()
  }

  func refreshSavedEpisodes() {
    let rows = fetchRows(FetchDescriptor(
      predicate: #Predicate { $0.isStarred == true },
      sortBy: [SortDescriptor(\.pubDate, order: .reverse)]))
    // Assign only on real change — an unconditional write invalidates every
    // observer (Library body, link counts) even when nothing moved.
    if let episodes = rows.map(libraryEpisodes), episodes != savedEpisodes {
      savedEpisodes = episodes
    }
  }

  func refreshDownloadedEpisodes() async {
    // Downloads can belong to shows browsed since the last load.
    loadAllPodcasts()
    await syncDownloadedFilesWithSwiftData()
    loadDownloadedEpisodes()
  }

  func refreshLatestEpisodes() {
    loadAllPodcasts()
    loadLatestEpisodes()
  }

  /// For screens coming back into view: rebuilds Latest only when a show was
  /// added, removed or published since the last build, because a build runs
  /// one fetch per show.
  func refreshLatestEpisodesIfNeeded() {
    loadAllPodcasts()
    guard Self.newestEpisodeDates(allPodcasts.filter(\.isSubscribed)) != latestBuiltFrom else { return }
    loadLatestEpisodes()
  }

  /// Checks every feed through the background sync, so what a pull finds is
  /// auto-downloaded and queued like any other new episode, and an unchanged
  /// feed costs one 304.
  func refreshAllPodcasts() async {
    isLoading = true
    let sync = BackgroundSyncManager.shared
    if sync.isSyncing {
      // One is already checking the same feeds.
      while sync.isSyncing, !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(200))
      }
    } else {
      await sync.syncNow(notifies: false)
    }

    refreshData()

    isLoading = false
    logger.info("Finished refreshing all podcasts")
  }

  // MARK: - Shows

  private func deduplicatePodcastModels() {
    guard let context = modelContext else { return }

    let descriptor = FetchDescriptor<PodcastInfoModel>(
      sortBy: [SortDescriptor(\.lastUpdated, order: .reverse)]
    )

    guard let allPodcasts = try? context.fetch(descriptor), allPodcasts.count > 1 else { return }

    var keptByKey: [String: PodcastInfoModel] = [:]
    var duplicates: [PodcastInfoModel] = []

    for podcast in allPodcasts {
      let key = Self.podcastDedupKey(for: podcast)
      if let existing = keptByKey[key] {
        let keepCurrent = podcast.isSubscribed && !existing.isSubscribed
        if keepCurrent {
          duplicates.append(existing)
          keptByKey[key] = podcast
        } else {
          duplicates.append(podcast)
        }
      } else {
        keptByKey[key] = podcast
      }
    }

    guard !duplicates.isEmpty else { return }

    for duplicate in duplicates {
      context.deletePodcast(duplicate)
    }
    context.saveOrLog()
    logger.warning("Removed \(duplicates.count) duplicate PodcastInfoModel entries")
  }

  private func loadAllPodcasts() {
    guard let context = modelContext else { return }

    // Load ALL podcasts (subscribed + browsed) for episode lookups
    let descriptor = FetchDescriptor<PodcastInfoModel>(
      sortBy: [SortDescriptor(\.dateAdded, order: .reverse)]
    )

    do {
      allPodcasts = try context.fetch(descriptor)
      podcastTitleMap = Dictionary(allPodcasts.map { ($0.title, $0) }, uniquingKeysWith: { _, later in later })
    } catch {
      logger.error("Failed to load all podcasts: \(error.localizedDescription, privacy: .public)")
    }
  }

  private static func newestEpisodeDates(_ shows: [PodcastInfoModel]) -> [UUID: Date] {
    shows.reduce(into: [:]) { $0[$1.id] = $1.latestEpisodeDate ?? .distantPast }
  }

  // MARK: - Episode Lists

  /// In Progress, History and Transcribed.
  func loadEpisodes(_ collection: LibraryEpisodeCollection) -> [LibraryEpisode] {
    var descriptor: FetchDescriptor<EpisodeDownloadModel>
    switch collection {
    case .inProgress:
      descriptor = FetchDescriptor(
        predicate: #Predicate { !$0.isCompleted && $0.lastPlaybackPosition > 0 },
        sortBy: [SortDescriptor(\.lastPlayedDate, order: .reverse)])
    case .history:
      descriptor = FetchDescriptor(
        predicate: #Predicate { $0.lastPlayedDate != nil },
        sortBy: [SortDescriptor(\.lastPlayedDate, order: .reverse)])
      descriptor.fetchLimit = 200
    case .transcribed:
      let ids = Array(TranscriptStore.shared.existingEpisodeIds())
      descriptor = FetchDescriptor(
        predicate: #Predicate { ids.contains($0.id) },
        sortBy: [SortDescriptor(\.pubDate, order: .reverse)])
    }
    return fetchRows(descriptor).map(libraryEpisodes) ?? []
  }

  private func loadDownloadedEpisodes() {
    let rows = fetchRows(FetchDescriptor(
      predicate: #Predicate { $0.localAudioPath != nil },
      sortBy: [SortDescriptor(\.pubDate, order: .reverse)]))
    guard let rows else { return }
    let episodes = libraryEpisodes(rows.filter(\.hasLocalAudioFile))
    if episodes != downloadedEpisodes { downloadedEpisodes = episodes }
  }

  /// The newest 50 of each followed show's first five episodes.
  private func loadLatestEpisodes() {
    let shows = allPodcasts.filter(\.isSubscribed)
    let newest = shows
      .flatMap { show in show.latestEpisodes(5).map { (show: show, info: $0) } }
      .sorted { ($0.info.pubDate ?? .distantPast) > ($1.info.pubDate ?? .distantPast) }
      .prefix(50)
    let ids = newest.map { EpisodeKeyUtils.makeKey(podcastTitle: $0.show.title, episodeTitle: $0.info.title) }
    guard let rows = fetchRows(FetchDescriptor(predicate: #Predicate { ids.contains($0.id) })) else { return }
    let rowsByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })

    let episodes = zip(ids, newest).map { id, episode in
      Self.libraryEpisode(id: id, info: episode.info, podcastTitle: episode.show.title, show: episode.show, row: rowsByID[id])
    }
    latestBuiltFrom = Self.newestEpisodeDates(shows)
    if episodes != latestEpisodes { latestEpisodes = episodes }
    updateAutoPlayCandidates()
  }

  /// Nil when the store couldn't be read, so a failed read doesn't empty a list.
  private func fetchRows(_ descriptor: FetchDescriptor<EpisodeDownloadModel>) -> [EpisodeDownloadModel]? {
    do {
      return try modelContext?.fetch(descriptor)
    } catch {
      logger.error("Episode fetch failed: \(error, privacy: .public)")
      return nil
    }
  }

  /// List entries for stored rows, each id once, with the feed's details where
  /// the show still has the episode: one small fetch per show instead of every
  /// catalog. An episode whose show was removed, or whose feed dropped it, is
  /// listed from its row alone.
  private func libraryEpisodes(_ rows: [EpisodeDownloadModel]) -> [LibraryEpisode] {
    var infoByTitle: [String: [String: PodcastEpisodeInfo]] = [:]
    for (podcastTitle, rows) in Dictionary(grouping: rows, by: \.podcastTitle) {
      guard let show = podcastTitleMap[podcastTitle] else { continue }
      let episodes = show.episodes(titled: Set(rows.map(\.episodeTitle)))
      infoByTitle[podcastTitle] = Dictionary(episodes.map { ($0.title, $0) }, uniquingKeysWith: { newest, _ in newest })
    }

    var seenIDs = Set<String>()
    return rows.filter { seenIDs.insert($0.id).inserted }.map { row in
      Self.libraryEpisode(
        id: row.id,
        info: infoByTitle[row.podcastTitle]?[row.episodeTitle] ?? PodcastEpisodeInfo(
          title: row.episodeTitle,
          pubDate: row.pubDate,
          audioURL: row.audioURL,
          imageURL: row.imageURL,
          duration: row.duration > 0 ? Int(row.duration) : nil
        ),
        podcastTitle: row.podcastTitle,
        show: podcastTitleMap[row.podcastTitle],
        row: row
      )
    }
  }

  private static func libraryEpisode(
    id: String, info: PodcastEpisodeInfo, podcastTitle: String, show: PodcastInfoModel?, row: EpisodeDownloadModel?
  ) -> LibraryEpisode {
    LibraryEpisode(
      id: id,
      podcastTitle: podcastTitle,
      imageURL: info.imageURL ?? show?.imageURL,
      language: show?.feedLanguage ?? "",
      episodeInfo: info,
      isStarred: row?.isStarred ?? false,
      isDownloaded: row?.hasLocalAudioFile ?? false,
      isCompleted: row?.isCompleted ?? false,
      lastPlaybackPosition: row?.lastPlaybackPosition ?? 0,
      savedDuration: row?.duration ?? 0
    )
  }

  /// Update the audio manager's auto-play candidates with unplayed episodes.
  /// Sorted: in-progress first (by saved position desc), then newest by pubDate.
  /// HomeViewModel will replace this list with the fully-scored Up Next order
  /// once the Home tab loads; this acts as a sensible fallback.
  private func updateAutoPlayCandidates() {
    let unplayedEpisodes = latestEpisodes
      .filter { !$0.isCompleted }
      .sorted { lhs, rhs in
        let aInProgress = lhs.lastPlaybackPosition > 60
        let bInProgress = rhs.lastPlaybackPosition > 60
        if aInProgress != bInProgress { return aInProgress }
        if aInProgress && bInProgress { return lhs.lastPlaybackPosition > rhs.lastPlaybackPosition }
        return (lhs.episodeInfo.pubDate ?? .distantPast) > (rhs.episodeInfo.pubDate ?? .distantPast)
      }
    AudioManager.shared.updateAutoPlayCandidates(unplayedEpisodes.compactMap { PlaybackEpisode($0) })
  }

  // MARK: - Downloads on Disk

  /// Lowercased basename → full path for every file in the audio directory,
  /// read off the main actor.
  private nonisolated static func indexAudioDirectory() async -> [String: String] {
    await Task.detached(priority: .background) { () -> [String: String] in
      let fm = FileManager.default
      let audioDir = FileStorageManager.platformAudioDirectory(fileManager: fm)

      var index: [String: String] = [:]  // lowercased basename → full path
      guard let contents = try? fm.contentsOfDirectory(
        at: audioDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
      ) else { return index }
      for url in contents where FileStorageManager.audioExtensions.contains(url.pathExtension.lowercased()) {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        index[name] = url.path
      }
      return index
    }.value
  }

  /// Reconciles `EpisodeDownloadModel.localAudioPath` against the audio
  /// directory on disk. `EpisodeDownloadModel` is the single source of truth
  /// for download state — this routine only ensures every row's `localAudioPath`
  /// reflects reality.
  ///
  /// Three passes, all driven by the model (not by `PodcastInfoModel`), so
  /// downloads belonging to unsubscribed or removed podcasts are reconciled
  /// the same as subscribed ones — fixes the bug where files survived a
  /// sandbox-container rotation but never reappeared in the Downloaded tab
  /// because discovery only iterated subscribed podcasts.
  ///
  /// 1. De-dup `EpisodeDownloadModel` rows that share an id.
  /// 2. For every row, align `localAudioPath` with what's on disk:
  ///    - If the stored path still resolves: keep it.
  ///    - Else look up by the episode's `audioBaseName`.
  ///    - Else clear (file truly gone).
  /// 3. Discover audio files no row claims, match them back to a
  ///    `PodcastInfoModel` episode, and create a new row. Files with no
  ///    matching episode anywhere are left alone (can't be unambiguously
  ///    reversed from their sanitized filename).
  private func syncDownloadedFilesWithSwiftData() async {
    #if DEBUG
    let signpostID = OSSignpostID(log: signpostLog)
    os_signpost(.begin, log: signpostLog, name: "LibraryViewModel.syncDisk", signpostID: signpostID)
    defer { os_signpost(.end, log: signpostLog, name: "LibraryViewModel.syncDisk", signpostID: signpostID) }
    #endif

    // Once per launch. Set before the scan suspends: a second pass running
    // alongside would add a second row for every file it recovers.
    guard let context = modelContext, !hasSyncedDownloads else { return }
    hasSyncedDownloads = true

    // 1. Fetch every download row.
    guard let allModels = fetchRows(FetchDescriptor()) else { return }

    // 1b. De-duplicate rows that share an id.
    let modelsById = Dictionary(allModels.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    if modelsById.count < allModels.count {
      let duplicateCount = allModels.count - modelsById.count
      let keptIds = Set(modelsById.values.map { ObjectIdentifier($0) })
      for model in allModels where !keptIds.contains(ObjectIdentifier(model)) {
        context.delete(model)
      }
      context.saveOrLog()
      logger.warning("Removed \(duplicateCount) duplicate EpisodeDownloadModel entries")
    }

    // 2. Single off-MainActor scan of the audio directory.
    let audioFileIndex = await Self.indexAudioDirectory()
    let pathsOnDisk = Set(audioFileIndex.values)

    // 3. Reconcile every row's localAudioPath against disk reality.
    //    Uses the row's own podcastTitle/episodeTitle, so podcasts whose
    //    PodcastInfoModel was deleted are reconciled the same as subscribed.
    var pathChanges = 0
    var claimedBasenames = Set<String>()
    for model in modelsById.values {
      // Happy path: stored path still resolves.
      if let existing = model.localAudioPath, pathsOnDisk.contains(existing) {
        let basename = URL(fileURLWithPath: existing)
          .deletingPathExtension().lastPathComponent.lowercased()
        claimedBasenames.insert(basename)
        continue
      }

      // Repair (sandbox rotation, manual relocation, etc.) via expected basename.
      let expected = FileStorageManager.audioBaseName(
        podcast: model.podcastTitle, episode: model.episodeTitle).lowercased()
      let repaired = audioFileIndex[expected]

      if model.localAudioPath != repaired {
        model.localAudioPath = repaired
        if repaired != nil, model.downloadedDate == nil {
          model.downloadedDate = Date.now
        }
        pathChanges += 1
      }
      if repaired != nil { claimedBasenames.insert(expected) }
    }

    // 4. Discover audio files no row claims. Match each against an episode
    //    in any podcast we know about, and create a row for it.
    var discoveredCount = 0
    let orphans = audioFileIndex.filter { !claimedBasenames.contains($0.key) }
    if !orphans.isEmpty {
      var episodesByBasename: [String: (PodcastInfo, PodcastEpisodeInfo)] = [:]
      // Loading a catalog is costly, so only shows an orphan's name starts with.
      for podcast in allPodcasts
      where orphans.keys.contains(where: { FileStorageManager.audioFile($0, mayBelongTo: podcast.title) }) {
        let info = podcast.podcastInfo
        for episode in info.episodes {
          let key = FileStorageManager.audioBaseName(podcast: info.title, episode: episode.title).lowercased()
          episodesByBasename[key] = (info, episode)
        }
      }

      for (basename, fullPath) in orphans {
        guard let (info, episode) = episodesByBasename[basename] else { continue }
        let modelKey = EpisodeKeyUtils.makeKey(podcastTitle: info.title, episodeTitle: episode.title)
        guard modelsById[modelKey] == nil, let audioURL = episode.audioURL else { continue }
        let newModel = EpisodeDownloadModel(
          episodeTitle: episode.title,
          podcastTitle: info.title,
          audioURL: audioURL,
          localAudioPath: fullPath,
          downloadedDate: Date.now,
          imageURL: episode.imageURL ?? info.imageURL,
          pubDate: episode.pubDate
        )
        context.insert(newModel)
        discoveredCount += 1
      }
    }

    if pathChanges > 0 || discoveredCount > 0 {
      context.saveOrLog()
      logger.info("Sync: updated \(pathChanges) paths, discovered \(discoveredCount) new models")
    }
  }
}
