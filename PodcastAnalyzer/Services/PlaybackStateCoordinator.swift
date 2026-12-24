//
//  PlaybackStateCoordinator.swift
//  PodcastAnalyzer
//

import CoreData
import Foundation
import SwiftData
import OSLog

@MainActor
@Observable
class PlaybackStateCoordinator {
  static var shared: PlaybackStateCoordinator?

  // Use Unit Separator (U+001F) as delimiter - same as DownloadManager for consistency
  private static let episodeKeyDelimiter = "\u{1F}"

  private var modelContext: ModelContext?
  private var remoteChangeTask: Task<Void, Never>?

  /// Pending debounced queue write. `saveQueue` rewrites every `QueueItemModel`
  /// row, and those rows live in the CloudKit-backed store, so a burst of
  /// mutations (drag-reorder, or Play Next tapped several times) would
  /// otherwise replicate N deletes + N inserts per tap. Coalesce them.
  private var queueWriteTask: Task<Void, Never>?
  private static let queueWriteDebounce = Duration.seconds(1)
  private let logger = Logger(
    subsystem: "com.podcast.analyzer", category: "PlaybackStateCoordinator")

  // Helper to create episode ID matching episode key format
  private func makeEpisodeId(podcastTitle: String, episodeTitle: String) -> String {
    return "\(podcastTitle)\(Self.episodeKeyDelimiter)\(episodeTitle)"
  }

  init(modelContext: ModelContext) {
    self.modelContext = modelContext
    observeRemoteChanges()
    Self.shared = self  // Keep singleton reference
  }

  private func observeRemoteChanges() {
    remoteChangeTask = Task { [weak self] in
      for await _ in NotificationCenter.default.notifications(named: .NSPersistentStoreRemoteChange) {
        self?.reloadQueueIfIdle()
      }
    }

    logger.info("Playback state coordinator initialized")
  }

  // No deinit — singleton lives for app lifetime.

  /// Look up the saved playback position for an episode from SwiftData.
  /// Returns 0 if no saved position or if the episode is already completed.
  static func savedPlaybackPosition(podcastTitle: String, episodeTitle: String) -> TimeInterval {
    guard let coordinator = shared, let context = coordinator.modelContext else { return 0 }
    let id = coordinator.makeEpisodeId(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == id }
    )
    guard let model = try? context.fetch(descriptor).first else { return 0 }
    // Don't resume completed episodes - start from beginning
    if model.isCompleted { return 0 }
    return model.lastPlaybackPosition
  }

  /// Whether an episode is marked played. False when it has no record.
  static func isCompleted(podcastTitle: String, episodeTitle: String) -> Bool {
    guard let coordinator = shared, let context = coordinator.modelContext else { return false }
    let id = coordinator.makeEpisodeId(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(predicate: #Predicate { $0.id == id })
    return (try? context.fetch(descriptor).first)?.isCompleted ?? false
  }

  // MARK: - Feed Lookup

  func feedURL(forPodcastTitle title: String) -> String? {
    guard let context = modelContext else { return nil }
    var descriptor = FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.title == title }
    )
    descriptor.fetchLimit = 1
    guard let url = try? context.fetch(descriptor).first?.rssUrl, !url.isEmpty else { return nil }
    return url
  }

  /// `episode` under its feed URL. Older rows saved a downloaded file's path,
  /// or nothing, which stops working once the download is gone.
  func withFeedURL(_ episode: PlaybackEpisode) -> PlaybackEpisode {
    guard episode.audioURL.isEmpty || URL(string: episode.audioURL)?.isFileURL == true,
      let feedURL = storedEpisode(for: episode)?.audioURL
    else { return episode }
    var repaired = episode
    repaired.audioURL = feedURL
    return repaired
  }

  /// The feed's own copy of `episode`; nil when its show isn't stored.
  func storedEpisode(for episode: PlaybackEpisode) -> PodcastEpisodeInfo? {
    let title = episode.podcastTitle
    var descriptor = FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.title == title }
    )
    descriptor.fetchLimit = 1
    return (try? modelContext?.fetch(descriptor))?.first?.episode(titled: episode.title)
  }

  /// Per-show playback overrides, or nil when the show isn't stored.
  /// Same rationale as `feedURL`: the audio manager stays free of SwiftData.
  func playbackOverrides(forPodcastTitle title: String) -> PodcastPlaybackOverrides? {
    guard let context = modelContext else { return nil }
    var descriptor = FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.title == title }
    )
    descriptor.fetchLimit = 1
    guard let model = try? context.fetch(descriptor).first else { return nil }
    return PodcastPlaybackOverrides(
      speed: model.playbackSpeedOverride,
      skipIntro: TimeInterval(model.skipIntroSeconds),
      skipOutro: TimeInterval(model.skipOutroSeconds)
    )
  }

  /// Whether the stored episode is marked played. Separate from
  /// `savedPlaybackPosition`, which folds completion into a 0 and so can't tell
  /// "finished" apart from "never started".
  func isCompleted(episodeId: String) -> Bool {
    guard let context = modelContext else { return false }
    var descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == episodeId }
    )
    descriptor.fetchLimit = 1
    return (try? context.fetch(descriptor).first)?.isCompleted ?? false
  }

  /// The stored row for `episode`, read through the main context so a star
  /// toggled anywhere in the app is the same object Now Playing observes.
  /// `createIfMissing` inserts one, so an episode never stored can be starred.
  func episodeModel(for episode: PlaybackEpisode, createIfMissing: Bool = false) -> EpisodeDownloadModel? {
    guard let context = modelContext else { return nil }
    let episodeId = episode.id
    var descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == episodeId }
    )
    descriptor.fetchLimit = 1
    if let model = try? context.fetch(descriptor).first { return model }
    guard createIfMissing else { return nil }
    let model = EpisodeDownloadModel(
      episodeTitle: episode.title,
      podcastTitle: episode.podcastTitle,
      audioURL: episode.audioURL,
      imageURL: episode.imageURL,
      pubDate: episode.pubDate
    )
    context.insert(model)
    return model
  }

  // MARK: - Queue Persistence

  func saveQueue(_ queue: [PlaybackEpisode]) {
    queueWriteTask?.cancel()
    queueWriteTask = Task { [weak self] in
      try? await Task.sleep(for: Self.queueWriteDebounce)
      guard !Task.isCancelled else { return }
      self?.writeQueue(queue)
      self?.queueWriteTask = nil
    }
  }

  /// Takes in an Up Next changed on another device. A pending local write is
  /// newer, so it wins.
  func reloadQueueIfIdle() {
    let audio = AudioManager.shared
    guard Self.shared === self, queueWriteTask == nil, audio.hasRestoredLastEpisode else { return }
    let stored = restoreQueue()
    if stored.map(\.id) != audio.queue.map(\.id) { audio.queue = stored }
  }

  /// Write any pending queue mutation immediately. Call on background/terminate
  /// so a debounce in flight isn't lost with the process.
  func flushQueueWrites(_ queue: [PlaybackEpisode]) {
    guard queueWriteTask != nil else { return }
    queueWriteTask?.cancel()
    queueWriteTask = nil
    writeQueue(queue)
  }

  /// Internal (not private) so tests can drive the persistence step directly
  /// without waiting out the debounce.
  func writeQueue(_ queue: [PlaybackEpisode]) {
    guard let context = modelContext else { return }

    // Delete all existing queue items
    do {
      try context.delete(model: QueueItemModel.self)
    } catch {
      logger.error("Failed to delete old queue items: \(error.localizedDescription, privacy: .public)")
    }

    // Insert new items with position indices
    for (index, episode) in queue.enumerated() {
      let item = QueueItemModel(from: episode, position: index)
      context.insert(item)
    }

    do {
      try context.save()
      logger.debug("Saved \(queue.count) queue items")
    } catch {
      logger.error("Failed to save queue: \(error.localizedDescription, privacy: .public)")
    }
  }

  func restoreQueue() -> [PlaybackEpisode] {
    guard let context = modelContext else { return [] }

    var descriptor = FetchDescriptor<QueueItemModel>(
      sortBy: [SortDescriptor(\.position)]
    )
    descriptor.fetchLimit = 50

    do {
      let items = try context.fetch(descriptor)
      // Two devices can each write a row for one episode before importing.
      var seen = Set<String>()
      let episodes = items.map { $0.toPlaybackEpisode() }.filter { seen.insert($0.id).inserted }
      logger.debug("Restored \(episodes.count) queue items")
      return episodes
    } catch {
      logger.error("Failed to restore queue: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  func savePlaybackPosition(update: PlaybackPositionUpdate) {
    guard let context = modelContext else { return }

    let id = makeEpisodeId(podcastTitle: update.podcastTitle, episodeTitle: update.episodeTitle)
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == id }
    )

    do {
      let results = try context.fetch(descriptor)

      let model: EpisodeDownloadModel
      if let existingModel = results.first {
        // Update existing model
        model = existingModel
        logger.debug("Updating existing episode model: \(update.episodeTitle)")
      } else {
        // Create new model automatically
        logger.info("Creating new episode model for: \(update.episodeTitle)")
        model = EpisodeDownloadModel(
          episodeTitle: update.episodeTitle,
          podcastTitle: update.podcastTitle,
          audioURL: update.audioURL
        )
        context.insert(model)
      }

      // Update playback state
      model.lastPlaybackPosition = update.position
      model.lastPlayedDate = Date()
      model.progressUpdatedAt = Date()

      // IMPORTANT: Always update duration from the player (this is the actual duration)
      if update.duration > 0 {
        model.duration = update.duration
      }

      // Reset completed status when replaying (position is before 90% of duration)
      // This allows users to re-listen and get fresh progress tracking
      if model.isCompleted && update.duration > 0 {
        let progressRatio = update.position / update.duration
        if progressRatio < 0.9 {
          model.setCompleted(false)
          logger.info(
            "Reset completed status for: \(update.episodeTitle) (replay detected at \(Int(progressRatio * 100))%)"
          )
        }
      }

      // Mark as completed if within 30 seconds of end
      let wasCompleted = model.isCompleted
      if update.duration > 0 && (update.duration - update.position) < 30 {
        model.setCompleted(true)
      }

      // Notify when completion state changes so UI (e.g. Up Next) can refresh
      if model.isCompleted != wasCompleted {
        if model.isCompleted {
          model.playCount += 1
        }
        NotificationCenter.default.post(name: .episodeCompletionChanged, object: nil)
      }

      try context.save()
      logger.info(
        "✅ Saved playback: \(update.episodeTitle) at \(Int(update.position))s / \(Int(update.duration))s"
      )

      PlaybackProgressSyncCoordinator.shared.push(from: model, force: update.forceSync)

    } catch {
      logger.error("Failed to save playback position: \(error.localizedDescription, privacy: .public)")
    }
  }
}
