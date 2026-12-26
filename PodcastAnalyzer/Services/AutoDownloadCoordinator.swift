//
//  AutoDownloadCoordinator.swift
//  PodcastAnalyzer
//
//  Single serialized actor that owns all auto-download decisions.
//  All download paths (feed refresh, network-eligible, power-eligible) funnel here.
//

import Foundation
import SwiftData
import OSLog

// MARK: - AutoDownloadTriggerReason

enum AutoDownloadTriggerReason: CustomStringConvertible, Sendable {
  case feedRefresh
  case networkBecameEligible
  case powerBecameEligible
  case manual

  nonisolated var description: String {
    switch self {
    case .feedRefresh:            "feedRefresh"
    case .networkBecameEligible:  "networkBecameEligible"
    case .powerBecameEligible:    "powerBecameEligible"
    case .manual:                 "manual"
    }
  }
}

// MARK: - AutoDownloadCoordinator

actor AutoDownloadCoordinator {
  static let shared = AutoDownloadCoordinator()
  private let logger = Logger(subsystem: "com.podcast.analyzer", category: "AutoDownloadCoordinator")
  private var isRunning = false
  private var pendingEpisodes: [(podcastTitle: String, episodeTitle: String, audioURL: String, language: String)] = []

  private init() {}

  // MARK: - Pending Episode Management

  /// Called by BackgroundSyncManager after each sync with newly discovered episodes.
  /// Merges rather than replaces so network/power retriggers can pick up episodes
  /// from multiple syncs if the user was offline for a while.
  func updatePendingEpisodes(_ episodes: [(podcastTitle: String, episodeTitle: String, audioURL: String, language: String)]) {
    let existingKeys = Set(pendingEpisodes.map { EpisodeKeyUtils.makeKey(podcastTitle: $0.podcastTitle, episodeTitle: $0.episodeTitle) })
    let fresh = episodes.filter {
      !existingKeys.contains(EpisodeKeyUtils.makeKey(podcastTitle: $0.podcastTitle, episodeTitle: $0.episodeTitle))
    }
    pendingEpisodes.append(contentsOf: fresh)
    logger.info("Pending auto-download pool: \(self.pendingEpisodes.count) episodes")
  }

  /// Remove an episode from the pending list after a successful download.
  func removePending(podcastTitle: String, episodeTitle: String) {
    pendingEpisodes.removeAll { $0.podcastTitle == podcastTitle && $0.episodeTitle == episodeTitle }
  }

  // MARK: - Run

  /// Network, power and storage gates for a run, read from MainActor state in
  /// one hop. Nil (after logging why) when this run should be skipped.
  private func eligibleRunSettings() async -> (container: ModelContainer, cacheLimit: Int)? {
    // Read all MainActor-isolated state in a single hop.
    let (networkOK, powerOK, container, cacheLimit) =
      await MainActor.run { () -> (Bool, Bool, ModelContainer?, Int) in
        let networkMonitor = NetworkMonitor.shared
        let powerMonitor = PowerMonitor.shared
        let allowCellular = UserDefaults.standard.bool(forKey: "allowCellularAutoDownload")
        let allowBattery = UserDefaults.standard.bool(forKey: "allowAutoDownloadOnBattery")
        let cacheLimit = UserDefaults.standard.integer(forKey: "episodeCacheLimit")  // 0 = unlimited

        let networkOK = networkMonitor.isOnWiFiOrEthernet
          || (allowCellular && networkMonitor.isCellular)
        let powerOK = powerMonitor.autoDownloadPowerAllowed(allowOnBattery: allowBattery)

        return (networkOK, powerOK, DownloadManager.shared.modelContainer, cacheLimit)
      }

    guard networkOK else {
      logger.info("Auto-download skipped: network not eligible")
      return nil
    }
    guard powerOK else {
      logger.info("Auto-download skipped: power not eligible")
      return nil
    }
    guard !ProcessInfo.processInfo.isLowPowerModeEnabled else {
      logger.info("Auto-download skipped: Low Power Mode active")
      return nil
    }
    guard let container else {
      logger.warning("Auto-download skipped: ModelContainer not available")
      return nil
    }
    return (container, cacheLimit)
  }

  func run(reason: AutoDownloadTriggerReason) async {
    guard !isRunning else {
      logger.debug("AutoDownloadCoordinator already running, skipping \(String(describing: reason))")
      return
    }
    guard !pendingEpisodes.isEmpty else { return }

    isRunning = true
    defer { isRunning = false }
    logger.info("AutoDownloadCoordinator.run(reason: \(String(describing: reason)))")

    guard let settings = await eligibleRunSettings() else { return }
    let (container, cacheLimit) = settings

    // Cache budget: count currently downloaded episodes.
    let ctx = ModelContext(container)
    var downloadedCount = 0
    if cacheLimit > 0 {
      let allDownloads = (try? ctx.fetch(FetchDescriptor<EpisodeDownloadModel>())) ?? []
      downloadedCount = allDownloads.filter { $0.localAudioPath != nil }.count
    }

    var downloadedThisRun = 0
    let snapshot = pendingEpisodes  // copy actor-isolated state before awaiting

    for ep in snapshot {
      // Cache budget enforcement.
      if cacheLimit > 0 && (downloadedCount + downloadedThisRun) >= cacheLimit { break }

      let podcastTitle = ep.podcastTitle
      let episodeTitle = ep.episodeTitle

      // Look up the subscribed podcast model.
      let podDescriptor = FetchDescriptor<PodcastInfoModel>(
        predicate: #Predicate { $0.title == podcastTitle && $0.isSubscribed == true }
      )
      guard let podcast = (try? ctx.fetch(podDescriptor))?.first else { continue }

      let policy = podcast.autoDownloadPolicy
      guard policy != .off else { continue }

      // Find the PodcastEpisodeInfo struct first so the filter can see the
      // episode's actual duration. Without this we'd always evaluate the
      // duration gate with `0` (unknown), so the user's minimum-duration
      // filter never took effect.
      guard let episode = podcast.episode(titled: episodeTitle),
            let audioURL = episode.audioURL, !audioURL.isEmpty
      else { continue }

      // Only what the policy would keep, or the next prune deletes it again.
      guard policy.covers(
        title: episodeTitle, pubDate: episode.pubDate, latestTitles: podcast.latestTitles(for: policy))
      else { continue }

      // Episode filter (include / exclude / minimum duration).
      guard EpisodeFilterEvaluator.shouldAutoDownload(
        episodeTitle: episodeTitle,
        durationSeconds: TimeInterval(episode.duration ?? 0),
        includeFilter: podcast.episodeFilterInclude,
        excludeFilter: podcast.episodeFilterExclude,
        minDurationSeconds: podcast.episodeFilterMinDuration
      ) else { continue }

      // Per-episode autoDownloadEnabled check.
      let epKey = EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
      let epDescriptor = FetchDescriptor<EpisodeDownloadModel>(
        predicate: #Predicate { $0.id == epKey }
      )
      let epModel = (try? ctx.fetch(epDescriptor))?.first
      if let epModel, !epModel.autoDownloadEnabled {
        logger.debug("Skipping \(episodeTitle): autoDownloadEnabled is false")
        continue
      }

      // Marked before the download starts: the row outlives a relaunch, which
      // a background download can finish across.
      let row = epModel ?? EpisodeDownloadModel(
        episodeTitle: episodeTitle, podcastTitle: podcastTitle, audioURL: audioURL,
        imageURL: episode.imageURL ?? podcast.imageURL, pubDate: episode.pubDate)
      if epModel == nil { ctx.insert(row) }
      // Pruning reads the date from this row: without one, a "last N days"
      // policy would delete the episode as soon as it landed.
      row.pubDate = episode.pubDate
      row.isAutoDownloaded = true
      try? ctx.save()

      // Enqueue on MainActor.
      await MainActor.run {
        DownloadManager.shared.downloadEpisode(
          episode: episode,
          podcastTitle: podcastTitle,
          language: ep.language,
          requestedByUser: false
        )
      }
      downloadedThisRun += 1
      logger.info("Auto-downloading: \(episodeTitle) (\(podcastTitle))")
    }

    logger.info("AutoDownloadCoordinator finished: \(downloadedThisRun) episodes enqueued")
    // New episodes push older ones out of a "latest N" window.
    await MainActor.run { DownloadManager.shared.pruneAutoDownloads() }
  }

  /// `backfill(podcastTitle:)` for every followed show, after the global
  /// policy or a bulk change.
  func backfillAll() async {
    guard let container = await DownloadManager.shared.modelContainer else { return }
    let descriptor = FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.isSubscribed == true })
    let titles = ((try? ModelContext(container).fetch(descriptor)) ?? []).map(\.title)
    for title in titles {
      await backfill(podcastTitle: title)
    }
  }

  /// Queues the episodes a show's policy covers that aren't downloaded yet,
  /// for when the policy is first set or widened. `.allNew` only ever means
  /// episodes yet to come, so it queues nothing.
  func backfill(podcastTitle: String) async {
    guard let container = await DownloadManager.shared.modelContainer else { return }
    let ctx = ModelContext(container)
    let descriptor = FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.title == podcastTitle && $0.isSubscribed == true }
    )
    guard let podcast = (try? ctx.fetch(descriptor))?.first else { return }
    let policy = podcast.autoDownloadPolicy
    let candidates: [PodcastEpisodeInfo] = switch policy {
    case .latest(let count): podcast.latestEpisodes(count)
    case .days: podcast.latestEpisodes(50).filter {
        policy.covers(title: $0.title, pubDate: $0.pubDate, latestTitles: [])
      }
    case .useDefault, .off, .allNew: []
    }
    guard !candidates.isEmpty else { return }
    updatePendingEpisodes(candidates.map {
      (podcastTitle: podcastTitle, episodeTitle: $0.title, audioURL: $0.audioURL ?? "",
       language: podcast.feedLanguage)
    })
    await run(reason: .manual)
  }
}
