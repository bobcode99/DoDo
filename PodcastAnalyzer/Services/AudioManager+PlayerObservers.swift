import AVFoundation
import Foundation
import OSLog
#if os(iOS)
import UIKit
#endif

extension AudioManager {
  func setupTimeObserver() {
    let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
    timeObserver = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
      MainActor.assumeIsolated {
        guard let self = self else { return }

        let newTime = time.seconds

        if let newDuration = self.player?.currentItem?.duration.seconds,
          newDuration.isFinite, newDuration > 0
        {
          if self.duration != newDuration {
            self.duration = newDuration

            self.savePlaybackState()
            self.updateWidgetPlaybackData()
          }
        }

        guard self.isPlaying, !self.suppressTimeObserverUntilSeekLands, self.seeksInFlight == 0
        else { return }

        let skipOutro = self.currentOverrides.skipOutro
        if skipOutro > 0, self.duration > 0, newTime >= self.duration - skipOutro {
          self.logger.info("Skip-outro reached, ending episode \(Int(skipOutro))s early")
          self.handlePlaybackEnded()
          return
        }

        let previousTime = self.currentTime
        if abs(newTime - self.currentTime) > 0.2 {
          self.currentTime = newTime
        }
        self.restampNowPlayingIfDrifted()

        self.updateCurrentCaption()
        self.endSleepTimerIfChapterEnded(from: previousTime, to: newTime)

        let currentSecond = Int(newTime)
        let previousSecond = Int(newTime - 0.25)
        if currentSecond % 5 == 0 && currentSecond != previousSecond {
          self.savePlaybackState()
          self.postPlaybackPositionUpdate()
          self.updateWidgetPlaybackData()
        }
      }
    }
  }

  func setupPlayerObservers(playerItem: AVPlayerItem) {
    playerEndedTask?.cancel()
    playerStalledTask?.cancel()
    playerFailedTask?.cancel()

    playerEndedTask = Task { @MainActor [weak self, weak playerItem] in
      guard let playerItem else { return }
      for await _ in NotificationCenter.default.notifications(named: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem) {
        self?.handleItemDidPlayToEnd(playerItem)
      }
    }

    playerStalledTask = Task { @MainActor [weak self, weak playerItem] in
      guard let playerItem else { return }
      for await _ in NotificationCenter.default.notifications(named: AVPlayerItem.playbackStalledNotification, object: playerItem) {
        self?.handlePlaybackStalled()
      }
    }

    playerFailedTask = Task { @MainActor [weak self, weak playerItem] in
      guard let playerItem else { return }
      for await notification in NotificationCenter.default.notifications(
        named: AVPlayerItem.failedToPlayToEndTimeNotification, object: playerItem)
      {
        let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
        self?.handlePlaybackFailure(error: error)
      }
    }
  }

  private func handlePlaybackStalled() {
    logger.warning("Playback stalled")
    guard isPlaying else { return }
    #if os(iOS)
    beginPlaybackBackgroundTask("PlaybackStalled")
    releasePlaybackBackgroundTaskOncePlaying()
    #endif
    player?.play()
    player?.rate = playbackRate
  }

  /// A dropped stream can post DidPlayToEndTime well before the real end.
  /// Treating that as finished would mark the episode played and skip to the
  /// next one, so retry from where it stopped first — once per episode, so a
  /// file that really is shorter than it claims still completes.
  /// Streams only: a downloaded file can't drop, and in a VBR MP3 the reported
  /// position can trail the precise duration, so the retry replayed its tail.
  private func handleItemDidPlayToEnd(_ item: AVPlayerItem) {
    let position = item.currentTime().seconds
    let length = item.duration.seconds
    let isStream = (item.asset as? AVURLAsset)?.url.isFileURL == false
    let endedEarly = isStream && isPlaying
      && length.isFinite && length > 0 && position.isFinite && position < length * 0.95
    if endedEarly, let episode = currentEpisode, falseEndRetryEpisodeId != episode.id {
      falseEndRetryEpisodeId = episode.id
      logger.warning("End reported at \(Int(position))s of \(Int(length))s — retrying from there")
      player?.seek(to: item.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
      player?.play()
      player?.rate = playbackRate
      return
    }
    handlePlaybackEnded()
  }

  func handlePlaybackFailure(error: Error?) {
    guard let episode = currentEpisode else { return }
    let nsError = error as NSError?
    logger.error(
      "Playback failed for \(episode.title, privacy: .public): \(error?.localizedDescription ?? "unknown", privacy: .public)")

    isPlaying = false
    markNowPlayingPosition()
    if currentTime > 0 {
      savePlaybackState()
      postPlaybackPositionUpdate(forceSync: true)
    }

    if duration > 0, currentTime >= Self.nearEndMinimumPlayed,
      currentTime + Self.nearEndTolerance >= duration
    {
      logger.info("Failure landed within \(Int(Self.nearEndTolerance))s of the end — completing instead")
      handlePlaybackEnded()
      return
    }

    if nsError?.domain == NSURLErrorDomain,
      nsError?.code != NSURLErrorNotConnectedToInternet,
      feedRefreshRetryEpisodeId != episode.id
    {
      feedRefreshRetryEpisodeId = episode.id
      // Read now: the task starts later, after whatever the user does next.
      let generation = playbackStateGeneration
      Task { @MainActor in await retryAfterFeedRefresh(episode: episode, generation: generation) }
      return
    }

    surfacePlaybackFailure(episode: episode, error: error)
  }

  private func retryAfterFeedRefresh(episode: PlaybackEpisode, generation: UInt64) async {
    logger.info("Refreshing feed for \(episode.podcastTitle, privacy: .public) before retrying playback")
    var freshURL: String?
    if let rssUrl = PlaybackStateCoordinator.shared?.feedURL(forPodcastTitle: episode.podcastTitle),
      let refreshed = try? await PodcastRssService().fetchPodcast(from: rssUrl)
    {
      freshURL = refreshed.episodes.first(where: { $0.title == episode.title })?.audioURL
    }
    // Another episode, a pause or a play while the feed loaded wins.
    guard generation == playbackStateGeneration else { return }
    guard let freshURL, freshURL != episode.audioURL else {
      logger.info("Feed refresh produced no new URL for \(episode.title, privacy: .public)")
      surfacePlaybackFailure(episode: episode, error: nil)
      return
    }

    logger.info("Retrying \(episode.title, privacy: .public) with refreshed enclosure URL")
    var retried = episode
    retried.audioURL = freshURL
    load(episode: retried, audioURL: freshURL, startTime: currentTime)
  }

  private func surfacePlaybackFailure(episode: PlaybackEpisode, error: Error?) {
    let message: String
    switch (error as NSError?)?.code {
    case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
      message = String(localized: "Lost the connection while playing \"\(episode.title)\". Download it to listen offline.")
    case NSURLErrorFileDoesNotExist, NSURLErrorResourceUnavailable, NSURLErrorBadServerResponse:
      message = String(localized: "\"\(episode.title)\" is no longer available from this podcast's server.")
    default:
      message = String(localized: "Couldn't play \"\(episode.title)\". The audio may be corrupt or unavailable.")
    }
    NotificationCenter.default.post(
      name: .audioPlaybackUnavailable,
      object: nil,
      userInfo: ["message": message, "episodeTitle": episode.title])
  }

  func handlePlaybackEnded() {
    logger.notice("Playback ended: \(self.currentEpisode?.title ?? "-", privacy: .public) (coordinator \(PlaybackStateCoordinator.shared == nil ? "missing" : "ready", privacy: .public), \(self.autoPlayCandidates.count, privacy: .public) auto-play candidates, queue \(self.queue.count, privacy: .public))")

    #if os(iOS)
    beginPlaybackBackgroundTask("PlaybackEnded")
    defer { releasePlaybackBackgroundTaskOncePlaying() }
    #endif

    // Skip-outro ends the episode with audio still running.
    player?.pause()
    isPlaying = false

    if duration > 0 {
      currentTime = duration
      postPlaybackPositionUpdate(forceSync: true)
    }

    if let currentId = currentEpisode?.id {
      removeFromAutoPlayCandidates(currentId)
    }

    // The last chapter ends with the episode.
    if sleepTimerOption == .endOfEpisode || sleepTimerOption == .endOfChapter {
      logger.info("Sleep timer: end of episode reached - stopping playback")
      sleepTimerOption = .off
      sleepTimerRemaining = 0
      currentTime = 0
      player?.seek(to: .zero)
      markNowPlayingPosition()
      clearPlaybackState()
      return
    }

    if !queue.isEmpty {
      logger.info("Playing next episode from queue")
      currentTime = 0
      playNextInQueue()
      return
    }

    let autoPlayEnabled = UserDefaults.standard.bool(forKey: Keys.autoPlayNextEpisode)
    let isCompleted: (PlaybackEpisode) -> Bool = {
      PlaybackStateCoordinator.isCompleted(podcastTitle: $0.podcastTitle, episodeTitle: $0.title)
    }
    var nextCandidate = Self.nextAutoPlayEpisode(
      from: autoPlayCandidates, excluding: currentEpisode?.id, isCompleted: isCompleted)
    // Offline, a downloaded one further down beats stopping on one that can't stream.
    if isOffline {
      nextCandidate = Self.nextAutoPlayEpisode(
        from: autoPlayCandidates, excluding: currentEpisode?.id,
        isCompleted: { isCompleted($0) || downloadedFileURL(for: $0) == nil }
      ) ?? nextCandidate
    }
    if autoPlayEnabled, let nextEpisode = nextCandidate {
      logger.notice("Auto-playing next episode: \(nextEpisode.title, privacy: .public)")
      currentTime = 0
      ensurePlaying(nextEpisode)
      return
    }

    suppressTimeObserverUntilSeekLands = true
    currentTime = 0
    markNowPlayingPosition()
    player?.seek(
      to: .zero,
      toleranceBefore: .zero,
      toleranceAfter: .zero
    ) { [weak self] _ in
      Task { @MainActor in
        self?.suppressTimeObserverUntilSeekLands = false
      }
    }
    clearPlaybackState()
  }

  #if os(iOS)
  private func beginPlaybackBackgroundTask(_ name: String) {
    endPlaybackBackgroundTask()
    playbackBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
      MainActor.assumeIsolated { self?.endPlaybackBackgroundTask() }
    }
  }

  /// Ending the assertion when the caller returns is too early: a streamed
  /// episode is still buffering, nothing is audible yet, and iOS suspends us
  /// before it starts. Keep it until the player is actually playing, or
  /// nothing is going to play.
  private func releasePlaybackBackgroundTaskOncePlaying() {
    Task { [weak self] in
      // ponytail: 0.5s poll, at most 30s (the assertion's own budget) — runs once per episode end.
      for _ in 0..<60 {
        guard let self, self.isPlaying, self.player?.timeControlStatus != .playing else { break }
        try? await Task.sleep(for: .milliseconds(500))
      }
      self?.endPlaybackBackgroundTask()
    }
  }

  private func endPlaybackBackgroundTask() {
    guard playbackBackgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(playbackBackgroundTask)
    playbackBackgroundTask = .invalid
  }
  #endif
}
