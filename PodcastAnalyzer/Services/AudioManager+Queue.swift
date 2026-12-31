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

  /// The queue, or the episode that would play once it is empty.
  var nextItems: [QueueItem] {
    queue.isEmpty ? [nextUnplayedCandidate].compactMap(\.self).map(QueueItem.episode) : queue
  }

  /// Play pressed with nothing loaded, or Siri asked for the next one. False
  /// when nothing can play now.
  @discardableResult
  func playUpNext() -> Bool {
    if !queue.isEmpty { return playNextInQueue() }
    guard let next = nextUnplayedCandidate else { return false }
    let canPlay = !isOffline || downloadedFileURL(for: next) != nil
    ensurePlaying(next)
    return canPlay
  }

  func upNextDidChange() {
    #if os(iOS)
    PhoneWatchSession.shared.pushUpNext(upNextEpisodes)
    #endif
    donateUpNextSuggestions()
  }

  /// The queue without its songs, for places that only know podcasts: the
  /// watch, CarPlay, Siri, Home and the synced store.
  var queuedEpisodes: [PlaybackEpisode] { queue.compactMap(\.episode) }

  var upNextEpisodes: [PlaybackEpisode] {
    let queuedIds = Set(queue.map(\.id))
    return queuedEpisodes + autoPlayCandidates.filter { !queuedIds.contains($0.id) }
  }

  func onQueueChanged() {
    PlaybackStateCoordinator.shared?.saveQueue(queue)
    prefetchUpcomingQueue()
  }

  private func prefetchUpcomingQueue() {
    guard NetworkMonitor.shared.isOnWiFiOrEthernet, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
    for episode in queuedEpisodes.prefix(2) {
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
    queue.append(.episode(episode))
    onQueueChanged()
    logger.info("Added to queue: \(episode.title) (\(self.queue.count)/\(self.maxQueueSize))")
    return true
  }

  func postQueueFull() {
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
    queue.insert(.episode(episode), at: 0)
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

  /// What is playing keeps playing.
  func clearQueue() {
    queue.removeAll()
    onQueueChanged()
    logger.info("Cleared the queue")
  }

  func moveInQueue(from source: IndexSet, to destination: Int) {
    var items = queue
    let sourceIndices = Array(source).sorted(by: >)

    var movedItems: [QueueItem] = []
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

  func updateAutoPlayCandidates(_ episodes: [PlaybackEpisode]) {
    autoPlayCandidates = episodes
    logger.info("Updated auto-play candidates: \(episodes.count) episodes")
  }

  func removeFromAutoPlayCandidates(_ episodeId: String) {
    autoPlayCandidates.removeAll { $0.id == episodeId }
  }

  // ponytail: a song downloaded in the Music app also plays offline, but MusicKit doesn't say which are.
  /// The first queued item that can play now: offline, only a downloaded episode.
  static func nextPlayableIndex(
    in queue: [QueueItem], isOffline: Bool, skippingSongs: Bool = false,
    isDownloaded: (PlaybackEpisode) -> Bool
  ) -> Int? {
    queue.firstIndex { item in
      switch item {
      case .episode(let episode): !isOffline || isDownloaded(episode)
      case .song: !isOffline && !skippingSongs
      }
    }
  }

  /// False when nothing queued can play now.
  @discardableResult
  func playNextInQueue(skippingSongs: Bool = false) -> Bool {
    guard let first = queue.first else {
      logger.info("Queue is empty")
      return false
    }
    guard let index = Self.nextPlayableIndex(
      in: queue, isOffline: isOffline, skippingSongs: skippingSongs,
      isDownloaded: { downloadedFileURL(for: $0) != nil })
    else {
      if isOffline { refuseOfflinePlayback(ofTitle: first.title) }
      return false
    }

    let next = queue.remove(at: index)
    onQueueChanged()
    switch next {
    case .episode(let episode): ensurePlaying(episode)
    case .song(let song): play(song: song)
    }
    logger.info("Playing next in queue: \(next.title)")
    return true
  }

  /// What follows an item that played to its end: the queue, else the next
  /// auto-play candidate. False when there is nothing to play.
  @discardableResult
  func playNextAutomatically(skippingSongs: Bool = false) -> Bool {
    currentTime = 0
    if playNextInQueue(skippingSongs: skippingSongs) { return true }
    // Refused offline, and said so: stop there instead of playing something else.
    if !queue.isEmpty, !skippingSongs { return true }
    if UserDefaults.standard.bool(forKey: Keys.autoPlayNextEpisode), let nextEpisode = nextUnplayedCandidate {
      logger.notice("Auto-playing next episode: \(nextEpisode.title, privacy: .public)")
      ensurePlaying(nextEpisode)
      return true
    }
    return false
  }

  /// False when it can't play now, and stays queued.
  @discardableResult
  func skipToQueueItem(at index: Int) -> Bool {
    guard index >= 0 && index < queue.count else { return false }
    // Nothing is dropped for an episode that can't play.
    if Self.nextPlayableIndex(
      in: [queue[index]], isOffline: isOffline, isDownloaded: { downloadedFileURL(for: $0) != nil }) == nil
    {
      refuseOfflinePlayback(ofTitle: queue[index].title)
      return false
    }

    let episodesToRemove = Array(queue.prefix(index))
    queue.removeFirst(index)
    onQueueChanged()

    playNextInQueue()

    logger.info("Skipped \(episodesToRemove.count) episodes in queue")
    return true
  }
}
