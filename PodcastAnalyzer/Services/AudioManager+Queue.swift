import AVFoundation
import Foundation
import OSLog

extension AudioManager {
  static func saveAutoPlayCandidates(_ episodes: [PlaybackEpisode], to defaults: UserDefaults = .standard) {
    let trimmed = episodes.map { episode in
      var episode = episode
      episode.episodeDescription = nil
      return episode
    }
    defaults.set(try? JSONEncoder().encode(trimmed), forKey: Keys.autoPlayCandidates)
  }

  static func loadAutoPlayCandidates(from defaults: UserDefaults = .standard) -> [PlaybackEpisode] {
    guard let data = defaults.data(forKey: Keys.autoPlayCandidates) else { return [] }
    return (try? JSONDecoder().decode([PlaybackEpisode].self, from: data)) ?? []
  }

  static func nextAutoPlayEpisode(
    from candidates: [PlaybackEpisode],
    excluding currentID: String?,
    isCompleted: (PlaybackEpisode) -> Bool
  ) -> PlaybackEpisode? {
    candidates.first { $0.id != currentID && !isCompleted($0) }
  }

  /// The first auto-play candidate that isn't played yet.
  var nextUnplayedCandidate: PlaybackEpisode? {
    let isCompleted: (PlaybackEpisode) -> Bool = {
      PlaybackStateCoordinator.isCompleted(podcastTitle: $0.podcastTitle, episodeTitle: $0.title)
    }
    let next = Self.nextAutoPlayEpisode(
      from: autoPlayCandidates, excluding: currentEpisode?.id, isCompleted: isCompleted)
    guard isOffline else { return next }
    // Offline, a downloaded one further down beats stopping on one that can't stream.
    return Self.nextAutoPlayEpisode(
      from: autoPlayCandidates, excluding: currentEpisode?.id,
      isCompleted: { isCompleted($0) || downloadedFileURL(for: $0) == nil }
    ) ?? next
  }

  /// Play pressed with nothing loaded.
  func playUpNext() {
    if !queue.isEmpty {
      playNextInQueue()
    } else if let next = nextUnplayedCandidate {
      ensurePlaying(next)
    }
  }

  func upNextDidChange() {
    #if os(iOS)
    PhoneWatchSession.shared.pushUpNext(upNextEpisodes)
    #endif
    donateUpNextSuggestions()
  }

  var upNextEpisodes: [PlaybackEpisode] {
    let queuedIds = Set(queue.map(\.id))
    return queue + autoPlayCandidates.filter { !queuedIds.contains($0.id) }
  }

  private func onQueueChanged() {
    PlaybackStateCoordinator.shared?.saveQueue(queue)
    prefetchUpcomingQueue()
  }

  private func prefetchUpcomingQueue() {
    guard NetworkMonitor.shared.isOnWiFiOrEthernet, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
    for episode in queue.prefix(2) {
      let state = DownloadManager.shared.getDownloadState(
        episodeTitle: episode.title, podcastTitle: episode.podcastTitle)
      guard state == .notDownloaded else { continue }
      logger.info("Prefetching queued episode \(episode.title)")
      DownloadManager.shared.downloadEpisode(
        episode: PodcastEpisodeInfo(
          title: episode.title,
          podcastEpisodeDescription: episode.episodeDescription,
          pubDate: episode.pubDate,
          audioURL: episode.audioURL,
          imageURL: episode.imageURL,
          duration: episode.duration,
          guid: episode.guid
        ),
        podcastTitle: episode.podcastTitle,
        requestedByUser: false
      )
    }
  }

  @discardableResult
  func addToQueue(_ episode: PlaybackEpisode) -> Bool {
    guard !queue.contains(where: { $0.id == episode.id }),
      currentEpisode?.id != episode.id
    else {
      logger.info("Episode already in queue or currently playing")
      return false
    }
    guard queue.count < maxQueueSize else {
      postQueueFull()
      return false
    }
    queue.append(episode)
    onQueueChanged()
    logger.info("Added to queue: \(episode.title) (\(self.queue.count)/\(self.maxQueueSize))")
    return true
  }

  private func postQueueFull() {
    logger.info("Queue is full (max \(self.maxQueueSize) episodes)")
    NotificationCenter.default.post(
      name: .queueLimitReached,
      object: nil,
      userInfo: [
        "message": String(
          localized: "Your queue is full at \(maxQueueSize) episodes. Remove something from the queue to add more.")
      ]
    )
  }

  @discardableResult
  func playNext(_ episode: PlaybackEpisode) -> Bool {
    let wasInQueue = queue.contains(where: { $0.id == episode.id })
    queue.removeAll { $0.id == episode.id }
    guard currentEpisode?.id != episode.id else {
      if wasInQueue { onQueueChanged() }
      logger.info("Episode is currently playing")
      return false
    }
    if !wasInQueue && queue.count >= maxQueueSize {
      postQueueFull()
      return false
    }
    queue.insert(episode, at: 0)
    onQueueChanged()
    logger.info("Play next: \(episode.title) (\(self.queue.count)/\(self.maxQueueSize))")
    return true
  }

  func pauseIfCurrent(episodeId: String) {
    guard currentEpisode?.id == episodeId, isPlaying else { return }
    pause()
  }

  func removeFromQueue(_ episode: PlaybackEpisode) {
    queue.removeAll { $0.id == episode.id }
    onQueueChanged()
    logger.info("Removed from queue: \(episode.title)")
  }

  func removeFromQueue(at index: Int) {
    guard index >= 0 && index < queue.count else { return }
    let episode = queue.remove(at: index)
    onQueueChanged()
    logger.info("Removed from queue at index \(index): \(episode.title)")
  }

  func moveInQueue(from source: IndexSet, to destination: Int) {
    var items = queue
    let sourceIndices = Array(source).sorted(by: >)

    var movedItems: [PlaybackEpisode] = []
    for index in sourceIndices {
      movedItems.insert(items.remove(at: index), at: 0)
    }

    let adjustedDestination = destination - source.filter { $0 < destination }.count

    for (offset, item) in movedItems.enumerated() {
      items.insert(item, at: adjustedDestination + offset)
    }

    queue = items
    onQueueChanged()
  }

  func clearQueue() {
    queue.removeAll()
    onQueueChanged()
    logger.info("Queue cleared")
  }

  func updateAutoPlayCandidates(_ episodes: [PlaybackEpisode]) {
    autoPlayCandidates = episodes
    logger.info("Updated auto-play candidates: \(episodes.count) episodes")
  }

  func addToAutoPlayCandidates(_ episodes: [PlaybackEpisode]) {
    let existingIds = Set(autoPlayCandidates.map { $0.id })
    let newEpisodes = episodes.filter { !existingIds.contains($0.id) }
    autoPlayCandidates.append(contentsOf: newEpisodes)
    if autoPlayCandidates.count > maxQueueSize {
      autoPlayCandidates = Array(autoPlayCandidates.suffix(maxQueueSize))
    }
    logger.info("Added \(newEpisodes.count) to auto-play candidates (total: \(self.autoPlayCandidates.count))")
  }

  func removeFromAutoPlayCandidates(_ episodeId: String) {
    autoPlayCandidates.removeAll { $0.id == episodeId }
  }

  /// The first queued episode that can play now: offline, only a downloaded one.
  static func nextPlayableIndex(
    in queue: [PlaybackEpisode], isOffline: Bool, isDownloaded: (PlaybackEpisode) -> Bool
  ) -> Int? {
    queue.indices.first { !isOffline || isDownloaded(queue[$0]) }
  }

  func playNextInQueue() {
    guard !queue.isEmpty else {
      logger.info("Queue is empty")
      return
    }
    guard let index = Self.nextPlayableIndex(
      in: queue, isOffline: isOffline, isDownloaded: { downloadedFileURL(for: $0) != nil })
    else {
      refuseOfflinePlayback(of: queue[0])
      return
    }

    let nextEpisode = queue.remove(at: index)
    onQueueChanged()
    ensurePlaying(nextEpisode)
    logger.info("Playing next in queue: \(nextEpisode.title)")
  }

  func skipToQueueItem(at index: Int) {
    guard index >= 0 && index < queue.count else { return }
    // Nothing is dropped for an episode that can't play.
    if isOffline, downloadedFileURL(for: queue[index]) == nil {
      refuseOfflinePlayback(of: queue[index])
      return
    }

    let episodesToRemove = Array(queue.prefix(index))
    queue.removeFirst(index)
    onQueueChanged()

    playNextInQueue()

    logger.info("Skipped \(episodesToRemove.count) episodes in queue")
  }
}
