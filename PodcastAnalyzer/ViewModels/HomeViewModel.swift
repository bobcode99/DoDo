//
//  HomeViewModel.swift
//  PodcastAnalyzer
//
//  ViewModel for Home tab - manages Up Next episodes and Popular Shows from Apple
//

import SwiftUI
import Foundation
import Observation
import SwiftData
import OSLog

@MainActor
@Observable
final class HomeViewModel {
  // Static cache shared across all instances to prevent duplicate API calls
  private static var cachedTopPodcasts: [AppleRSSPodcast] = []
  private static var cachedRegion: String = ""
  // Replace boolean flag with Task to allow joining
  private static var loadingTask: Task<[AppleRSSPodcast], Error>?
  private static var loadingRegion: String?

  // Up Next episodes (unplayed from subscribed podcasts)
  var upNextEpisodes: [LibraryEpisode] = []
  // Scored version — used by HomeView cards to show reason badges
  var scoredUpNextEpisodes: [ScoredEpisode] = []
  /// The categories listened to most, for "Your Top Categories".
  var topCategories: [PodcastGenre] = []
  /// False until the first full Up Next load lands, so the section can tell
  /// "still loading" from "nothing to suggest" instead of flashing its empty state.
  private(set) var hasLoadedUpNext = false
  /// Stable ID list for `.animation(value:)` — avoids allocating a new array in view body.
  var scoredUpNextIDs: [String] { scoredUpNextEpisodes.map(\.id) }

  /// Number of in-progress (Continue Listening) episodes in the Up Next list,
  /// excluding the currently playing episode.  Used by the view to show the section subtitle.
  var continueListeningCount: Int {
    let nowPlayingId = AudioManager.shared.currentEpisode?.id
    return scoredUpNextEpisodes.count { scored in
      guard scored.episode.id != nowPlayingId else { return false }
      if case .inProgress = scored.reason { return true }
      return false
    }
  }

  // Top podcasts from Apple RSS - observable instance properties that sync with static cache
  var topPodcasts: [AppleRSSPodcast] = []
  var isLoadingTopPodcasts = false

  /// When the currently-shown Popular Shows list was fetched from the network — or,
  /// when painted from the on-disk cache, that cache's saved time. Drives the
  /// freshness caption ("Updated 2h ago" / "Offline · saved 2h ago").
  var popularShowsFetchedAt: Date?

  /// True once a successful *network* fetch has populated Popular Shows this session.
  /// Gates reconnect-refresh so a Wi-Fi blip doesn't reshuffle an already-fresh list.
  @ObservationIgnored
  private var hasFreshPopularShowsThisSession = false

  /// Region the currently-displayed `topPodcasts` belong to (from disk hydrate, the
  /// in-memory cache, or a network fetch). Lets a refresh keep the list on screen for
  /// a same-region swap and only blank it when actually switching regions.
  @ObservationIgnored
  private var displayedRegion: String?

  /// True when connectivity has been determined and we're offline. Lets Popular Shows
  /// caption itself as saved/offline instead of showing a load error.
  var isOffline: Bool {
    NetworkMonitor.shared.hasReceivedFirstUpdate && !NetworkMonitor.shared.isConnected
  }

  // Trending episodes from top podcasts
  var trendingEpisodes: [ApplePodcastService.TrendingEpisode] = []
  var isLoadingTrendingEpisodes = false

  // Region selection - synced with Settings
  var selectedRegion: String = "us" {
    didSet {
      if oldValue != selectedRegion {
        // Persist through DiscoveryRegions rather than writing the key here:
        // it owns "is this selection still ticked", which a raw write bypasses.
        DiscoveryRegions.shared.select(selectedRegion, notify: false)
        regionChangeTask?.cancel()
        if isHomeVisible {
          regionChangeTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshDiscoveryContent(forceRefresh: true)
          }
        } else {
          needsDiscoveryRefresh = true
          invalidateDiscoveryContent()
        }
      }
    }
  }

  @ObservationIgnored
  private var loadTask: Task<Void, Never>?

  /// Chart ids with a subscription under way, so a second tap on the same show is a no-op.
  @ObservationIgnored
  private var subscribingIds: Set<String> = []

  @ObservationIgnored
  private var regionChangeTask: Task<Void, Never>?

  @ObservationIgnored
  private var podcastInfoModelList: [PodcastInfoModel] = []

  @ObservationIgnored
  private let applePodcastService = ApplePodcastService()

  @ObservationIgnored
  private let rssService = PodcastRssService()

  @ObservationIgnored
  private var modelContext: ModelContext?

  @ObservationIgnored
  private let logger = Logger(subsystem: "com.podcast.analyzer", category: "HomeViewModel")

  // Flag to prevent redundant loads
  @ObservationIgnored
  private var hasLoadedInitialContent = false

  @ObservationIgnored
  private var isHomeVisible = false

  @ObservationIgnored
  private var needsDiscoveryRefresh = false

  // Task for region change observation
  @ObservationIgnored
  private var regionObserverTask: Task<Void, Never>?

  // Task for episode completion observation
  @ObservationIgnored
  private var completionObserverTask: Task<Void, Never>?

  // Task observing connectivity restoration to refresh stale discovery content
  @ObservationIgnored
  private var reconnectObserverTask: Task<Void, Never>?

  // Task observing background/foreground sync completion so new episodes
  // appear on Home without a pull-to-refresh
  @ObservationIgnored
  private var syncObserverTask: Task<Void, Never>?

  // Track current playing episode to detect changes
  @ObservationIgnored
  private var lastCurrentEpisodeId: String?
  /// Queue contents at the last Up Next reload. Compared by id list so a
  /// reorder counts as a change but an unrelated player tick does not.
  private var lastQueueIds: [String] = []
  /// `PlaybackProgressSyncCoordinator.mergeCount` at the last Up Next reload.
  @ObservationIgnored private var lastMergeCount = 0

  // Use Unit Separator (U+001F) as delimiter
  private static let episodeKeyDelimiter = "\u{1F}"

  nonisolated private static func hasLocalAudioFile(_ path: String?) -> Bool {
    guard let path, !path.isEmpty else { return false }
    return FileManager.default.fileExists(atPath: path)
  }

  private static func isEpisodeInProgress(model: EpisodeDownloadModel?) -> Bool {
    guard let model else { return false }
    return model.lastPlaybackPosition > UpNextSuggestionEngine.inProgressMinSeconds
  }

  /// Build an Up Next row for an episode the scored pool doesn't contain —
  /// the now-playing episode or a queued one from an unsubscribed show.
  /// `language` is empty because a `PlaybackEpisode` doesn't carry one; only
  /// transcription reads it, and these rows are never a transcription source.
  private static func makeLibraryEpisode(
    from playbackEpisode: PlaybackEpisode,
    model: EpisodeDownloadModel?
  ) -> LibraryEpisode {
    LibraryEpisode(
      id: playbackEpisode.id,
      podcastTitle: playbackEpisode.podcastTitle,
      imageURL: playbackEpisode.imageURL,
      language: "",
      episodeInfo: PodcastEpisodeInfo(
        title: playbackEpisode.title,
        podcastEpisodeDescription: playbackEpisode.episodeDescription,
        pubDate: playbackEpisode.pubDate,
        audioURL: playbackEpisode.audioURL,
        imageURL: playbackEpisode.imageURL,
        duration: playbackEpisode.duration,
        guid: playbackEpisode.guid
      ),
      isStarred: model?.isStarred ?? false,
      isDownloaded: hasLocalAudioFile(model?.localAudioPath),
      isCompleted: false,
      lastPlaybackPosition: model?.lastPlaybackPosition ?? 0,
      savedDuration: model?.duration ?? 0
    )
  }

  /// Whether the "Top Episodes" section should be shown (cached from UserDefaults)
  var showTrendingEpisodes: Bool {
    UserDefaults.standard.object(forKey: "showTrendingEpisodes") == nil ||
    UserDefaults.standard.bool(forKey: "showTrendingEpisodes")
  }

  /// Storefronts Home offers, in the user's order. Only the ticked ones — the
  /// full catalogue is 174 entries and belongs in Settings, not in a switcher.
  var availableRegions: [Storefront] {
    DiscoveryRegions.shared.enabledStorefronts
  }

  var selectedStorefront: Storefront {
    DiscoveryRegions.shared.storefront(for: selectedRegion)
  }

  var selectedRegionName: String {
    "\(selectedStorefront.flag) \(selectedStorefront.name)"
  }

  var selectedRegionFlag: String {
    selectedStorefront.flag
  }

  init() {
    // DiscoveryRegions resolves this: a stored region that has since been
    // unticked falls back to the first one still enabled, so Home never opens
    // on a region the user removed.
    selectedRegion = DiscoveryRegions.shared.selected

    // Restore from static cache if available for current region
    if !Self.cachedTopPodcasts.isEmpty && Self.cachedRegion == selectedRegion {
      topPodcasts = Self.cachedTopPodcasts
    }
    // Otherwise paint Popular Shows from the on-disk cache for an instant first frame
    // (works with no internet too); a network refresh later swaps in fresh data.
    hydratePopularShowsFromDisk()
    trendingEpisodes = DiscoveryCacheStore.loadTrendingEpisodes(region: selectedRegion) ?? []

    // Observers are started lazily in restartObserversIfNeeded() (called from setModelContext),
    // so they survive tab-switch cleanup/onAppear cycles without creating duplicates.

    // Refresh Up Next when the currently playing episode or the queue changes,
    // or when progress arrives from another device
    startCurrentEpisodeObserver()
  }

  private func startCurrentEpisodeObserver() {
    withObservationTracking {
      _ = AudioManager.shared.currentEpisode
      _ = AudioManager.shared.queue
      _ = PlaybackProgressSyncCoordinator.shared.mergeCount
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        let newId = AudioManager.shared.currentEpisode?.id
        let newQueueIds = AudioManager.shared.queue.map(\.id)
        let newMergeCount = PlaybackProgressSyncCoordinator.shared.mergeCount
        if newId != self.lastCurrentEpisodeId || newQueueIds != self.lastQueueIds
          || newMergeCount != self.lastMergeCount
        {
          self.lastCurrentEpisodeId = newId
          self.lastQueueIds = newQueueIds
          self.lastMergeCount = newMergeCount
          await self.loadUpNextEpisodes()
        }
        // Re-register for next change
        self.startCurrentEpisodeObserver()
      }
    }
  }

  func setModelContext(_ context: ModelContext) {
    self.modelContext = context
    isHomeVisible = true
    seedUpNextWithCurrentEpisode(context: context)
    // Restart long-lived observers that cleanup() may have cancelled on tab switch.
    restartObserversIfNeeded()
    if !hasLoadedInitialContent {
      startInitialLoadIfNeeded()
    } else if needsDiscoveryRefresh || loadedChartLengths != Self.chartLengths {
      regionChangeTask?.cancel()
      regionChangeTask = Task { [weak self] in
        guard let self else { return }
        await self.refreshDiscoveryContent(forceRefresh: true)
      }
    }
  }

  /// The first frame shows what the user was listening to, read straight from
  /// the store (one keyed fetch, no feed decoding). The scored list replaces it
  /// when `loadAll()` lands.
  private func seedUpNextWithCurrentEpisode(context: ModelContext) {
    guard !hasLoadedUpNext, upNextEpisodes.isEmpty else { return }
    guard let current = AudioManager.shared.currentEpisode else { return }
    let key = Self.makeEpisodeKey(podcastTitle: current.podcastTitle, episodeTitle: current.title)
    let model = try? context.fetch(
      FetchDescriptor<EpisodeDownloadModel>(predicate: #Predicate { $0.id == key })
    ).first
    guard model?.isCompleted != true else { return }
    let episode = Self.makeLibraryEpisode(from: current, model: model)
    upNextEpisodes = [episode]
    scoredUpNextEpisodes = [ScoredEpisode(
      episode: episode, downloadModel: model,
      score: .infinity, reason: .none, progressRatio: model?.progress ?? 0)]
  }

  /// Restart notification-observer tasks that are cancelled by cleanup() on tab switch.
  /// Safe to call multiple times — only creates a new task when the existing one is nil.
  private func restartObserversIfNeeded() {
    if regionObserverTask == nil {
      regionObserverTask = Task {
        for await notification in NotificationCenter.default.notifications(named: .podcastRegionChanged) {
          if let newRegion = notification.object as? String {
            selectedRegion = newRegion
          }
        }
      }
    }
    if completionObserverTask == nil {
      completionObserverTask = Task {
        for await _ in NotificationCenter.default.notifications(named: .episodeCompletionChanged) {
          await loadUpNextEpisodes()
        }
      }
    }
    if reconnectObserverTask == nil {
      reconnectObserverTask = Task { [weak self] in
        for await _ in NotificationCenter.default.notifications(named: .networkDidReconnect) {
          guard let self, self.isHomeVisible else { continue }
          // Only refresh when we're showing stale (disk-cached) or empty content —
          // never reshuffle a list that's already fresh this session.
          guard !self.hasFreshPopularShowsThisSession || self.topPodcasts.isEmpty else { continue }
          await self.refreshDiscoveryContent(forceRefresh: true)
        }
      }
    }
    if syncObserverTask == nil {
      syncObserverTask = Task { [weak self] in
        for await notification in NotificationCenter.default.notifications(named: .podcastSyncCompleted) {
          guard let self else { return }
          // Only reload when the sync actually found episodes — the notification
          // also fires for timestamp-only updates.
          let newCount = notification.userInfo?["newEpisodeCount"] as? Int ?? 0
          guard newCount > 0 else { continue }
          await self.loadPodcastFeeds()
          await self.loadUpNextEpisodes()
        }
      }
    }
  }

  // MARK: - Load All Data

  /// The chart lengths the shown charts were fetched with; a change in
  /// Settings makes Home refetch when it next appears.
  @ObservationIgnored private var loadedChartLengths: [Int] = []
  private static var chartLengths: [Int] { [DiscoveryChartLength.episodes, DiscoveryChartLength.shows] }

  private func loadAll(forceRefresh: Bool = false) async {
    loadedChartLengths = Self.chartLengths
    // Load feeds first, then episodes (episodes depend on feeds)
    await loadPodcastFeeds()
    // The two charts are independent requests, so all three load together.
    async let upNextTask: () = loadUpNextEpisodes()
    async let topPodcastsTask: () = loadTopPodcasts(forceRefresh: forceRefresh)
    async let trendingTask: () = loadTrendingEpisodes(forceRefresh: forceRefresh)
    _ = await (upNextTask, topPodcastsTask, trendingTask)
  }

  func refresh() async {
    needsDiscoveryRefresh = false
    await loadAll(forceRefresh: true)
    hasLoadedInitialContent = true
  }

  private func startInitialLoadIfNeeded() {
    guard loadTask == nil else { return }

    loadTask = Task { [weak self] in
      guard let self else { return }
      defer { self.loadTask = nil }

      await self.loadAll()

      if !Task.isCancelled {
        self.hasLoadedInitialContent = true
        self.needsDiscoveryRefresh = false
      }
    }
  }

  private func refreshDiscoveryContent(forceRefresh: Bool) async {
    loadedChartLengths = Self.chartLengths
    // Swap the old region's Top Episodes for the new region's saved list (or
    // the placeholder) at once, like Popular Shows does.
    isLoadingTrendingEpisodes = true
    if Self.cachedTrendingRegion != selectedRegion {
      trendingEpisodes = DiscoveryCacheStore.loadTrendingEpisodes(region: selectedRegion) ?? []
    }
    async let topPodcastsTask: () = loadTopPodcasts(forceRefresh: forceRefresh)
    async let trendingTask: () = loadTrendingEpisodes(forceRefresh: forceRefresh)
    _ = await (topPodcastsTask, trendingTask)

    if !Task.isCancelled {
      needsDiscoveryRefresh = false
    }
  }

  private func invalidateDiscoveryContent() {
    topPodcasts = []
    trendingEpisodes = []
    isLoadingTopPodcasts = false
    isLoadingTrendingEpisodes = false
    popularShowsFetchedAt = nil
    hasFreshPopularShowsThisSession = false
    displayedRegion = nil
    Self.cachedTopPodcasts = []
    Self.cachedTrendingEpisodes = []
    Self.cachedRegion = ""
    Self.cachedTrendingRegion = ""
  }

  // MARK: - Load Podcasts

  private func loadPodcastFeeds() async {
    guard let context = modelContext else { return }

    // Only load subscribed podcasts (not browsed/cached ones)
    let descriptor = FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.isSubscribed == true },
      sortBy: [SortDescriptor(\.lastUpdated, order: .reverse)]
    )

    do {
      podcastInfoModelList = try context.fetch(descriptor)
      logger.info("Loaded \(self.podcastInfoModelList.count) subscribed podcasts")
    } catch {
      logger.error("Failed to load podcasts: \(error.localizedDescription, privacy: .public)")
    }
  }

}

// Loading and episode actions, split from the class body to keep it a readable
// size; same file, so they still reach the model's private state.
extension HomeViewModel {
  // MARK: - Up Next Episodes

  /// Unplayed candidates for the engine (in-progress, plus up to 10 unstarted per
  /// show), each tagged with its show's play count and most recent play.
  private func upNextCandidates(
    from allModels: [EpisodeDownloadModel],
    modelsByKey: [String: EpisodeDownloadModel]
  ) -> [EpisodeInput] {
    // Compute per-podcast aggregates for UpNextSuggestionEngine signals
    var podcastPlayCounts: [String: Int] = [:]
    var podcastRecentPlayDates: [String: Date] = [:]
    var startedTitles: [String: Set<String>] = [:]
    for model in allModels {
      startedTitles[model.podcastTitle, default: []].insert(model.episodeTitle)
      podcastPlayCounts[model.podcastTitle, default: 0] += model.playCount
      if let playedDate = model.lastPlayedDate {
        if let existing = podcastRecentPlayDates[model.podcastTitle] {
          if playedDate > existing { podcastRecentPlayDates[model.podcastTitle] = playedDate }
        } else {
          podcastRecentPlayDates[model.podcastTitle] = playedDate
        }
      }
    }

    // Build EpisodeInput candidates (unplayed, up to 10 per podcast)
    var inputs: [EpisodeInput] = []

    for podcastModel in podcastInfoModelList {
      let podcastTitle = podcastModel.title
      var unstartedCount = 0
      let maxUnstarted = 10

      // Enough of the newest to find ten unstarted ones, plus any older
      // episode with saved state, which may be in progress.
      let started = startedTitles[podcastTitle] ?? []
      let newest = podcastModel.latestEpisodes(maxUnstarted + started.count)
      let older = started.subtracting(newest.map(\.title))
      let episodes = older.isEmpty ? newest : newest + podcastModel.episodes(titled: older)

      for episode in episodes {
        let key = Self.makeEpisodeKey(podcastTitle: podcastTitle, episodeTitle: episode.title)
        let model = modelsByKey[key]

        guard model?.isCompleted != true else { continue }

        let inProgress = Self.isEpisodeInProgress(model: model)
        if !inProgress {
          guard unstartedCount < maxUnstarted else { continue }
          unstartedCount += 1
        }

        let libraryEpisode = LibraryEpisode(
          id: key,
          podcastTitle: podcastTitle,
          imageURL: episode.imageURL ?? podcastModel.imageURL,
          language: podcastModel.feedLanguage,
          episodeInfo: episode,
          isStarred: model?.isStarred ?? false,
          isDownloaded: Self.hasLocalAudioFile(model?.localAudioPath),
          isCompleted: model?.isCompleted ?? false,
          lastPlaybackPosition: model?.lastPlaybackPosition ?? 0,
          savedDuration: model?.duration ?? 0
        )

        inputs.append(EpisodeInput(
          episode: libraryEpisode,
          downloadModel: model,
          podcastTotalPlayCount: podcastPlayCounts[podcastTitle] ?? 0,
          podcastMostRecentPlayDate: podcastRecentPlayDates[podcastTitle]
        ))
      }
    }
    return inputs
  }

  /// The play queue, in order, ahead of the scored rows (minus the now-playing
  /// episode); queued rows get an `.inQueue` badge in `scoredByKey`.
  private func prependingQueue(
    to result: [LibraryEpisode],
    scoredByKey: inout [String: ScoredEpisode],
    modelsByKey: [String: EpisodeDownloadModel],
    currentKey: String?
  ) -> [LibraryEpisode] {
    let queuedEpisodes = AudioManager.shared.queue
    guard !queuedEpisodes.isEmpty else { return result }
    var queuedRows: [LibraryEpisode] = []
    for (index, playbackEpisode) in queuedEpisodes.enumerated() {
      let key = playbackEpisode.id
      guard key != currentKey else { continue }
      let model = modelsByKey[key]
      let libraryEpisode = scoredByKey[key]?.episode
        ?? Self.makeLibraryEpisode(from: playbackEpisode, model: model)
      queuedRows.append(libraryEpisode)
      // Overwrite any scored entry: the badge should say the episode is
      // queued, which is more useful than why the engine would have picked it.
      scoredByKey[key] = ScoredEpisode(
        episode: libraryEpisode,
        downloadModel: model,
        score: .infinity,
        reason: .inQueue(position: index + 1),
        progressRatio: scoredByKey[key]?.progressRatio ?? 0
      )
    }
    return UpNextSuggestionEngine.merge(queued: queuedRows, scored: result)
  }

  private func loadUpNextEpisodes() async {
    guard let context = modelContext else { return }

    // Batch fetch all EpisodeDownloadModels once (instead of N+1 individual queries)
    let allDescriptor = FetchDescriptor<EpisodeDownloadModel>()
    let allModels = (try? context.fetch(allDescriptor)) ?? []
    var modelsByKey: [String: EpisodeDownloadModel] = [:]
    for model in allModels {
      modelsByKey[model.id] = model
    }

    let inputs = upNextCandidates(from: allModels, modelsByKey: modelsByKey)

    // ── Score a large pool; the engine returns a single composite-ordered list ──
    let allScored = UpNextSuggestionEngine().score(inputs: inputs, limit: 50)
    var scoredByKey: [String: ScoredEpisode] = [:]
    for scored in allScored { scoredByKey[scored.id] = scored }

    // Now-playing key (pinned to position 0 below).
    let currentEpisode = AudioManager.shared.currentEpisode
    let currentKey: String? = currentEpisode.map {
      Self.makeEpisodeKey(podcastTitle: $0.podcastTitle, episodeTitle: $0.title)
    }

    // Apple-Podcasts-style flat ordering: take the engine's composite-sorted output,
    // exclude the current episode, and filter dismissed rows whose dismissal hasn't
    // been superseded by a later play (replaying resurfaces a removed episode).
    let flat = allScored.filter { scored in
      guard scored.episode.id != currentKey else { return false }
      guard let model = modelsByKey[scored.episode.id] else { return true }
      if let dismissed = model.upNextDismissedAt {
        let lastPlay = model.lastPlayedDate ?? .distantPast
        return dismissed <= lastPlay
      }
      return true
    }

    var result: [LibraryEpisode] = flat.map(\.episode)

    // ── Prepend the real play queue ───────────────────────────────────────────
    // Play Next / Add to Queue used to drop an episode into a queue this
    // surface never rendered, so explicit intent vanished from the screen where
    // it was expressed. Queued episodes lead the list, in queue order, ahead of
    // anything the scoring engine inferred. A queued episode may come from an
    // unsubscribed show and so be absent from the scored pool entirely — hence
    // the synthetic fallback.
    result = prependingQueue(to: result, scoredByKey: &scoredByKey, modelsByKey: modelsByKey, currentKey: currentKey)

    // ── Prepend Tier 1 ────────────────────────────────────────────────────────
    if let currentEpisode, let key = currentKey {
      let currentModel = modelsByKey[key]
      if currentModel?.isCompleted != true {
        result.removeAll { $0.id == key }
        let libraryEpisode = scoredByKey[key]?.episode
          ?? Self.makeLibraryEpisode(from: currentEpisode, model: currentModel)
        result.insert(libraryEpisode, at: 0)
        // Ensure the injected entry is scoreable by the view
        if scoredByKey[key] == nil {
          scoredByKey[key] = ScoredEpisode(
            episode: libraryEpisode, downloadModel: currentModel,
            score: .infinity, reason: .none, progressRatio: 0)
        }
      }
    }

    upNextEpisodes = result
    hasLoadedUpNext = true
    let top = ListeningCategories.top(TopCategoryCount.most, from: allModels, in: context)
    if top != topCategories { topCategories = top }
    scoredUpNextEpisodes = result.compactMap { episode in
      if let existing = scoredByKey[episode.id] { return existing }
      return ScoredEpisode(episode: episode, downloadModel: modelsByKey[episode.id],
                           score: .infinity, reason: .none, progressRatio: 0)
    }
    let inProgressCount = scoredUpNextEpisodes.count { scored in
      if case .inProgress = scored.reason { true } else { false }
    }
    logger.info("Loaded \(self.upNextEpisodes.count) up-next episodes (inProgress=\(inProgressCount))")

    // Populate auto-play candidates from up next episodes, excluding the currently playing episode
    let currentPlayingId = AudioManager.shared.currentEpisode?.id
    let autoPlayEpisodes = upNextEpisodes.compactMap { episode -> PlaybackEpisode? in
      guard episode.id != currentPlayingId else { return nil }
      guard let audioURL = episode.episodeInfo.audioURL else { return nil }
      return PlaybackEpisode(
        id: episode.id,
        title: episode.episodeInfo.title,
        podcastTitle: episode.podcastTitle,
        audioURL: audioURL,
        imageURL: episode.imageURL,
        episodeDescription: episode.episodeInfo.podcastEpisodeDescription,
        pubDate: episode.episodeInfo.pubDate,
        duration: episode.episodeInfo.duration,
        guid: episode.episodeInfo.guid
      )
    }
    // Replace (not append) so the scored Up Next order is authoritative
    AudioManager.shared.updateAutoPlayCandidates(autoPlayEpisodes)
  }

  private static func makeEpisodeKey(podcastTitle: String, episodeTitle: String) -> String {
    "\(podcastTitle)\(episodeKeyDelimiter)\(episodeTitle)"
  }

  // MARK: - Episode Actions

  /// Play an episode - delegate to audio manager
  func playEpisode(_ episode: LibraryEpisode) {
    let audioURL = episode.episodeInfo.audioURL ?? ""
    let playbackEpisode = PlaybackEpisode(
      id: episode.id,
      title: episode.episodeInfo.title,
      podcastTitle: episode.podcastTitle,
      audioURL: audioURL,
      imageURL: episode.imageURL,
      episodeDescription: episode.episodeInfo.podcastEpisodeDescription,
      pubDate: episode.episodeInfo.pubDate,
      duration: episode.episodeInfo.duration,
      guid: episode.episodeInfo.guid
    )
    // Live store, not `episode.lastPlaybackPosition`: the Up Next snapshot is
    // built once and isn't refreshed on position saves, so an episode played to
    // near the end resumed from wherever it was when Home loaded.
    let startTime = PlaybackStateCoordinator.savedPlaybackPosition(
      podcastTitle: episode.podcastTitle, episodeTitle: episode.episodeInfo.title)
    AudioManager.shared.play(
      episode: playbackEpisode,
      audioURL: audioURL,
      startTime: startTime,
      imageURL: episode.imageURL,
      useDefaultSpeed: startTime == 0
    )
  }

  /// Mark episode as played and remove from Up Next
  func markAsPlayed(_ episode: LibraryEpisode) {
    guard let context = modelContext else { return }

    let key = Self.makeEpisodeKey(podcastTitle: episode.podcastTitle, episodeTitle: episode.episodeInfo.title)
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == key }
    )

    if let model = try? context.fetch(descriptor).first {
      model.setCompleted(true)
      model.lastPlaybackPosition = 0
      context.saveOrLog()
    } else {
      // Create new model if doesn't exist
      let model = EpisodeDownloadModel(
        episodeTitle: episode.episodeInfo.title,
        podcastTitle: episode.podcastTitle,
        audioURL: episode.episodeInfo.audioURL ?? "",
        isCompleted: true,
        imageURL: episode.imageURL,
        pubDate: episode.episodeInfo.pubDate
      )
      context.insert(model)
      context.saveOrLog()
    }
    // Post notification — the completion observer will reload Up Next
    NotificationCenter.default.post(name: .episodeCompletionChanged, object: nil)
  }

  /// Hide an episode from Up Next without marking it played (Apple Podcasts "Remove" semantics).
  /// Replaying the episode resurfaces it because `lastPlayedDate` overtakes `upNextDismissedAt`.
  func dismissFromUpNext(_ episode: LibraryEpisode) {
    guard let context = modelContext else { return }

    let key = Self.makeEpisodeKey(podcastTitle: episode.podcastTitle, episodeTitle: episode.episodeInfo.title)
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == key }
    )

    if let model = try? context.fetch(descriptor).first {
      model.upNextDismissedAt = Date.now
    } else {
      let model = EpisodeDownloadModel(
        episodeTitle: episode.episodeInfo.title,
        podcastTitle: episode.podcastTitle,
        audioURL: episode.episodeInfo.audioURL ?? "",
        imageURL: episode.imageURL,
        pubDate: episode.episodeInfo.pubDate,
        upNextDismissedAt: Date.now
      )
      context.insert(model)
    }
    context.saveOrLog()
    NotificationCenter.default.post(name: .episodeCompletionChanged, object: nil)
  }

  // MARK: - Load Top Podcasts

  /// Shared fetch for a region's chart with retry and limit fallback: some
  /// regions return 500 for high limits, so step down 200 → 100 → 50.
  private func makeTopPodcastsTask(region regionToLoad: String) -> Task<[AppleRSSPodcast], Error> {
    Task { () -> [AppleRSSPodcast] in
      // Some regions return 500 for high limits, so step down from the
      // chosen length.
      let chosen = DiscoveryChartLength.shows
      let limits = [chosen] + [100, 50].filter { $0 < chosen }
      var lastError: Error?
      for limit in limits {
        do {
          return try await applePodcastService.fetchTopPodcasts(region: regionToLoad, limit: limit)
        } catch {
          lastError = error
          let isServerError = (error as NSError).domain == NSURLErrorDomain ||
                              (error as? URLError)?.code == .badServerResponse
          if isServerError {
            logger.warning("Region \(regionToLoad) failed with limit \(limit), trying smaller: \(error.localizedDescription, privacy: .public)")
            try? await Task.sleep(for: .milliseconds(300))
            continue
          }
          throw error
        }
      }
      throw lastError ?? URLError(.unknown)
    }
  }

  private func loadTopPodcasts(forceRefresh: Bool = false) async {
    let regionToLoad = selectedRegion

    // Use cached data if available for this region (unless force refresh)
    if !forceRefresh && !Self.cachedTopPodcasts.isEmpty && Self.cachedRegion == regionToLoad {
      // Sync instance property from cache (for UI updates)
      if topPodcasts.isEmpty {
        topPodcasts = Self.cachedTopPodcasts
      }
      // Restore the freshness timestamp from disk if a new instance is reusing the
      // in-memory cache without having stamped it yet.
      if popularShowsFetchedAt == nil {
        popularShowsFetchedAt = DiscoveryCacheStore.loadTopPodcasts(region: regionToLoad)?.fetchedAt
      }
      displayedRegion = regionToLoad
      logger.debug("Using cached top podcasts for \(regionToLoad)")
      return
    }

    // Join existing task if it matches our region (prevents duplicate requests)
    if let task = Self.loadingTask, Self.loadingRegion == regionToLoad {
      isLoadingTopPodcasts = true
      do {
        let podcasts = try await task.value
        if selectedRegion == regionToLoad {
          topPodcasts = podcasts
          displayedRegion = regionToLoad
          popularShowsFetchedAt = Date.now
          hasFreshPopularShowsThisSession = true
        }
      } catch {
        logger.error("Joined task failed: \(error.localizedDescription, privacy: .public)")
      }
      isLoadingTopPodcasts = false
      return
    }

    // Start new task
    logger.info("Starting new top podcasts load for \(regionToLoad)")
    isLoadingTopPodcasts = true
    Self.loadingRegion = regionToLoad

    // Switching region: the old rows belong to the wrong country, so they go —
    // but blanking to nothing strands the user on an empty screen if the new
    // region then fails to load. Paint that region's saved chart if we have
    // one, so a failure degrades to stale-but-real rather than empty.
    if let shown = displayedRegion, shown != regionToLoad {
      let saved = DiscoveryCacheStore.loadTopPodcasts(region: regionToLoad)
      topPodcasts = saved?.podcasts ?? []
      popularShowsFetchedAt = saved?.fetchedAt
      displayedRegion = saved == nil ? nil : regionToLoad
      Self.cachedTopPodcasts = saved?.podcasts ?? []
      Self.cachedRegion = saved == nil ? "" : regionToLoad
    }

    let task = makeTopPodcastsTask(region: regionToLoad)
    Self.loadingTask = task

    do {
      let podcasts = try await task.value
      // Update both static cache and observable instance property
      Self.cachedTopPodcasts = podcasts
      Self.cachedRegion = regionToLoad
      // Persist for offline browsing + an instant cold-launch paint next time.
      DiscoveryCacheStore.saveTopPodcasts(podcasts, region: regionToLoad)

      // Update instance property only if region hasn't changed
      if selectedRegion == regionToLoad {
        topPodcasts = podcasts
        displayedRegion = regionToLoad
        popularShowsFetchedAt = Date.now
        hasFreshPopularShowsThisSession = true
      }
      logger.info("Loaded \(podcasts.count) top podcasts for \(regionToLoad)")
    } catch {
      logger.error("Failed to load top podcasts: \(error.localizedDescription, privacy: .public)")
      // Keep something on screen. The chart changes slowly, so last week's
      // ranking beats an empty list — the freshness caption already says how
      // old it is, and goes on to say "Offline" when that's the cause.
      if topPodcasts.isEmpty, selectedRegion == regionToLoad,
         let saved = DiscoveryCacheStore.loadTopPodcasts(region: regionToLoad) {
        topPodcasts = saved.podcasts
        popularShowsFetchedAt = saved.fetchedAt
        displayedRegion = regionToLoad
        Self.cachedTopPodcasts = saved.podcasts
        Self.cachedRegion = regionToLoad
        logger.info("Fetch failed; showing \(saved.podcasts.count) saved podcasts for \(regionToLoad)")
      }
    }

    // Cleanup static state if it's still ours
    if Self.loadingRegion == regionToLoad {
      Self.loadingRegion = nil
      Self.loadingTask = nil
    }

    isLoadingTopPodcasts = false
  }

  /// Paint Popular Shows from the on-disk cache when we have nothing to show yet.
  /// Cheap, synchronous, best-effort — gives an instant first frame on cold launch and
  /// keeps the tab browsable with no internet. No-op once `topPodcasts` is populated
  /// (live data always wins).
  private func hydratePopularShowsFromDisk() {
    guard topPodcasts.isEmpty,
          let cached = DiscoveryCacheStore.loadTopPodcasts(region: selectedRegion) else { return }
    topPodcasts = cached.podcasts
    popularShowsFetchedAt = cached.fetchedAt
    displayedRegion = selectedRegion
    // Deliberately NOT writing the static in-memory cache here: that flag means
    // "fetched from network this session" and gates the launch refresh. Disk data is
    // from a previous session, so we still want a fresh fetch to run and swap in.
    logger.debug("Hydrated \(cached.podcasts.count) popular shows from disk for \(self.selectedRegion)")
  }

  /// Check if a podcast is already subscribed by name
  func isAlreadySubscribed(_ podcast: AppleRSSPodcast) -> Bool {
    podcastInfoModelList.contains { $0.title == podcast.name }
  }

  // MARK: - Subscribe to Podcast

  enum SubscribeError: LocalizedError {
    case feedNotFound

    var errorDescription: String? {
      switch self {
      case .feedNotFound: String(localized: "Couldn't find an RSS feed for this podcast.")
      }
    }
  }

  /// For callers with nowhere to show a failure; the log is all they get.
  func subscribeToPodcast(_ podcast: AppleRSSPodcast) {
    Task {
      do {
        try await subscribe(to: podcast)
      } catch {
        logger.error("Failed to subscribe: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Not tied to Home's lifetime: leaving the tab, or subscribing to a second
  /// show, must not abort a subscription that is already under way.
  func subscribe(to podcast: AppleRSSPodcast) async throws {
    guard let context = modelContext, subscribingIds.insert(podcast.id).inserted else { return }
    defer { subscribingIds.remove(podcast.id) }

    guard let feedUrl = try await applePodcastService.lookupPodcast(collectionId: podcast.id)?.feedUrl else {
      logger.error("Could not find RSS feed for \(podcast.name)")
      throw SubscribeError.feedNotFound
    }

    let podcastInfo = try await rssService.fetchPodcast(from: feedUrl)

    if let existingByRSS = try? context.fetch(FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.rssUrl == feedUrl }
    )).first {
      existingByRSS.setSubscribed(true)
      existingByRSS.applyPodcastInfo(podcastInfo)
      existingByRSS.lastUpdated = Date.now
      try context.save()
      await loadPodcastFeeds()
      await loadUpNextEpisodes()
      logger.info("Reused existing podcast row for \(podcastInfo.title)")
      return
    }

    let title = podcastInfo.title
    if let existingByTitle = try? context.fetch(FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.title == title }
    )).first {
      existingByTitle.setSubscribed(true)
      existingByTitle.applyPodcastInfo(podcastInfo)
      existingByTitle.lastUpdated = Date.now
      try context.save()
      await loadPodcastFeeds()
      await loadUpNextEpisodes()
      logger.info("Reused title-matched podcast row for \(podcastInfo.title)")
      return
    }

    let model = context.insertPodcast(podcastInfo)
    try context.save()
    SubscriptionSyncCoordinator.shared.sync(from: model)
    podcastInfoModelList.insert(model, at: 0)
    await loadUpNextEpisodes()
    logger.info("Successfully subscribed to \(podcastInfo.title)")
  }

  // MARK: - Trending Episodes

  private static var cachedTrendingEpisodes: [ApplePodcastService.TrendingEpisode] = []
  private static var cachedTrendingRegion: String = ""

  private func loadTrendingEpisodes(forceRefresh: Bool = false) async {
    let regionToLoad = selectedRegion

    // Use cache if available
    if !forceRefresh && !Self.cachedTrendingEpisodes.isEmpty && Self.cachedTrendingRegion == regionToLoad {
      // Unconditional: init may have painted an older list from disk.
      trendingEpisodes = Self.cachedTrendingEpisodes
      return
    }

    isLoadingTrendingEpisodes = true
    defer { isLoadingTrendingEpisodes = false }
    // Apple's episode chart. Offline or failed, this is [] rather than a
    // throw: treat empty as "nothing fresh" and never wipe what's on screen.
    let episodes: [ApplePodcastService.TrendingEpisode]
    do {
      episodes = try await applePodcastService.fetchTopEpisodes(
        region: regionToLoad, limit: DiscoveryChartLength.episodes)
    } catch {
      logger.warning("Top episodes chart failed for \(regionToLoad): \(error.localizedDescription, privacy: .public)")
      episodes = []
    }
    guard !episodes.isEmpty else {
      logger.warning("No trending episodes fetched for \(regionToLoad); keeping saved list")
      if trendingEpisodes.isEmpty, selectedRegion == regionToLoad {
        trendingEpisodes = DiscoveryCacheStore.loadTrendingEpisodes(region: regionToLoad) ?? []
      }
      return
    }
    Self.cachedTrendingEpisodes = episodes
    Self.cachedTrendingRegion = regionToLoad
    DiscoveryCacheStore.saveTrendingEpisodes(episodes, region: regionToLoad)
    if selectedRegion == regionToLoad {
      trendingEpisodes = episodes
    }
    logger.info("Loaded \(episodes.count) trending episodes for \(regionToLoad)")
  }

  func cleanup() {
    isHomeVisible = false
    loadTask?.cancel()
    loadTask = nil
    regionObserverTask?.cancel()
    regionObserverTask = nil
    regionChangeTask?.cancel()
    regionChangeTask = nil
    completionObserverTask?.cancel()
    completionObserverTask = nil
    reconnectObserverTask?.cancel()
    reconnectObserverTask = nil
    syncObserverTask?.cancel()
    syncObserverTask = nil
  }

  // MARK: - Find Podcast Model

  func findPodcastModel(for podcastTitle: String) -> PodcastInfoModel? {
    podcastInfoModelList.first { $0.title == podcastTitle }
  }

  // MARK: - Star/Unstar Episode

  func toggleStar(for episode: LibraryEpisode) {
    guard let context = modelContext else { return }

    let key = Self.makeEpisodeKey(podcastTitle: episode.podcastTitle, episodeTitle: episode.episodeInfo.title)
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == key }
    )

    if let model = try? context.fetch(descriptor).first {
      model.isStarred.toggle()
      context.saveOrLog()
    } else {
      // Create new model if doesn't exist
      let model = EpisodeDownloadModel(
        episodeTitle: episode.episodeInfo.title,
        podcastTitle: episode.podcastTitle,
        audioURL: episode.episodeInfo.audioURL ?? "",
        isStarred: true,
        imageURL: episode.imageURL,
        pubDate: episode.episodeInfo.pubDate
      )
      context.insert(model)
      context.saveOrLog()
    }
  }

  // MARK: - Mark Played/Unplayed Episode

  func togglePlayed(for episode: LibraryEpisode) {
    guard let context = modelContext else { return }

    let key = Self.makeEpisodeKey(podcastTitle: episode.podcastTitle, episodeTitle: episode.episodeInfo.title)
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == key }
    )

    if let model = try? context.fetch(descriptor).first {
      // Stop the episode first if it's the one playing — pause writes the live
      // position, and that write must land before the played flag is set or it
      // reads as a replay and clears it again.
      if !model.isCompleted {
        AudioManager.shared.pauseIfCurrent(episodeId: key)
      }
      model.setCompleted(!model.isCompleted)
      model.lastPlaybackPosition = 0
      context.saveOrLog()
    } else {
      // Create new model if doesn't exist
      let model = EpisodeDownloadModel(
        episodeTitle: episode.episodeInfo.title,
        podcastTitle: episode.podcastTitle,
        audioURL: episode.episodeInfo.audioURL ?? "",
        isCompleted: true,
        imageURL: episode.imageURL,
        pubDate: episode.episodeInfo.pubDate
      )
      context.insert(model)
      context.saveOrLog()
    }

    // Post notification — the completion observer will reload Up Next
    NotificationCenter.default.post(name: .episodeCompletionChanged, object: nil)
  }
}
