import AVFoundation
import Foundation
import OSLog

extension AudioManager {
  func restoreLastEpisode() {
    guard !hasRestoredLastEpisode else { return }
    hasRestoredLastEpisode = true

    if let coordinator = PlaybackStateCoordinator.shared {
      queue = coordinator.restoreQueue()
    }

    guard let state = loadLastPlaybackState() else {
      logger.info("No previous playback state to restore")
      return
    }

    currentEpisode = state.episode
    // The store also has progress synced from other devices.
    let saved = PlaybackStateCoordinator.savedPlaybackPosition(
      podcastTitle: state.episode.podcastTitle, episodeTitle: state.episode.title)
    currentTime = saved > 0 ? saved : state.time
    duration = state.duration

    if let url = resolvePlayableURL(for: state.episode) {
      let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: url.isFileURL])
      loadRealDuration(from: asset)
      loadChapters(for: state.episode, from: asset)
    }

    logger.info("Restored last episode: \(state.episode.title) at \(state.time)s / \(state.duration)s")
    // So a Play from headphones or the car reaches DoDo after a relaunch,
    // before anything has played. This is the app-level claim only; it does
    // not take the Lock Screen from another app.
    claimNowPlaying()
  }

  private func resolvePlayableURL(for episode: PlaybackEpisode) -> URL? {
    if case .downloaded(let localPath) = DownloadManager.shared.getDownloadState(
      episodeTitle: episode.title, podcastTitle: episode.podcastTitle),
      FileManager.default.fileExists(atPath: localPath)
    {
      return URL(fileURLWithPath: localPath)
    }
    return URL(string: episode.audioURL)
  }

  func loadRealDuration(from asset: AVURLAsset) {
    durationLoadTask?.cancel()
    durationLoadTask = Task { [weak self] in
      guard let loaded = try? await asset.load(.duration) else { return }
      let seconds = loaded.seconds
      guard seconds.isFinite, seconds > 0, !Task.isCancelled else { return }
      await MainActor.run {
        guard let self else { return }
        guard abs(self.duration - seconds) > 1 else { return }
        self.duration = seconds
        self.savePlaybackState()
        self.updateWidgetPlaybackData(positionDate: self.pausedPositionDate)
      }
    }
  }

  /// Moves the loaded episode to where another device left it, so Play here
  /// doesn't start from the old spot and sync that back over the newer one.
  /// Posts no position update: that would stamp this device as the latest.
  func adoptSyncedPosition(_ position: TimeInterval, listenedAt: Date, episodeID: String) {
    guard currentEpisode?.id == episodeID, !isPlaying else { return }
    // The long-pause rewind counts from when it was last heard, on any device.
    pausedAt = listenedAt
    guard abs(position - currentTime) > 1 else { return }
    player?.seek(
      to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    currentTime = position
    markNowPlayingPosition()
    savePlaybackState()
    updateWidgetPlaybackData(positionDate: listenedAt)
  }

  func syncPlaybackProgressNow() {
    postPlaybackPositionUpdate(forceSync: true)
  }

  func postPlaybackPositionUpdate(forceSync: Bool = false) {
    guard let episode = currentEpisode, duration > 0 else { return }

    let update = PlaybackPositionUpdate(
      episodeTitle: episode.title,
      podcastTitle: episode.podcastTitle,
      position: currentTime,
      duration: duration,
      audioURL: episode.audioURL,
      forceSync: forceSync
    )

    NotificationCenter.default.post(
      name: .playbackPositionDidUpdate,
      object: nil,
      userInfo: ["update": update]
    )
  }

  func savePlaybackState(imageURL: String? = nil) {
    guard let episode = currentEpisode else { return }

    UserDefaults.standard.set(episode.title, forKey: Keys.lastEpisodeTitle)
    UserDefaults.standard.set(episode.podcastTitle, forKey: Keys.lastPodcastTitle)
    UserDefaults.standard.set(currentTime, forKey: Keys.lastPlaybackTime)
    if duration > 0 {
      UserDefaults.standard.set(duration, forKey: Keys.lastDuration)
    }
    UserDefaults.standard.set(episode.audioURL, forKey: Keys.lastAudioURL)
    if let imageURL = imageURL {
      UserDefaults.standard.set(imageURL, forKey: Keys.lastImageURL)
    }
    if let desc = episode.episodeDescription {
      UserDefaults.standard.set(desc, forKey: Keys.lastEpisodeDescription)
    }
    if let pubDate = episode.pubDate {
      UserDefaults.standard.set(pubDate, forKey: Keys.lastEpisodePubDate)
    }
    if let guid = episode.guid {
      UserDefaults.standard.set(guid, forKey: Keys.lastEpisodeGuid)
    }

    logger.debug("Saved playback state: \(episode.title) at \(self.currentTime)s / \(self.duration)s")
  }

  func loadLastPlaybackState() -> (episode: PlaybackEpisode, time: TimeInterval, duration: TimeInterval, imageURL: String?)?
  {
    guard let title = UserDefaults.standard.string(forKey: Keys.lastEpisodeTitle),
      let podcastTitle = UserDefaults.standard.string(forKey: Keys.lastPodcastTitle),
      let audioURL = UserDefaults.standard.string(forKey: Keys.lastAudioURL)
    else {
      return nil
    }

    let time = UserDefaults.standard.double(forKey: Keys.lastPlaybackTime)
    let savedDuration = UserDefaults.standard.double(forKey: Keys.lastDuration)
    let imageURL = UserDefaults.standard.string(forKey: Keys.lastImageURL)

    let episodeDescription = UserDefaults.standard.string(forKey: Keys.lastEpisodeDescription)
    let pubDate = UserDefaults.standard.object(forKey: Keys.lastEpisodePubDate) as? Date
    let guid = UserDefaults.standard.string(forKey: Keys.lastEpisodeGuid)

    let episode = PlaybackEpisode(
      id: "\(podcastTitle)\(Self.episodeKeyDelimiter)\(title)",
      title: title,
      podcastTitle: podcastTitle,
      audioURL: audioURL,
      imageURL: imageURL,
      episodeDescription: episodeDescription,
      pubDate: pubDate,
      duration: savedDuration > 0 ? Int(savedDuration) : nil,
      guid: guid
    )

    return (episode, time, savedDuration, imageURL)
  }

  func loadPlaybackRate() {
    let savedRate = UserDefaults.standard.float(forKey: Keys.playbackRate)
    playbackRate = savedRate > 0 ? savedRate : 1.0
  }

  func clearPlaybackState() {
    UserDefaults.standard.removeObject(forKey: Keys.lastEpisodeTitle)
    UserDefaults.standard.removeObject(forKey: Keys.lastPodcastTitle)
    UserDefaults.standard.removeObject(forKey: Keys.lastPlaybackTime)
    UserDefaults.standard.removeObject(forKey: Keys.lastDuration)
    UserDefaults.standard.removeObject(forKey: Keys.lastAudioURL)
    UserDefaults.standard.removeObject(forKey: Keys.lastImageURL)
    UserDefaults.standard.removeObject(forKey: Keys.lastEpisodeDescription)
    UserDefaults.standard.removeObject(forKey: Keys.lastEpisodePubDate)
    UserDefaults.standard.removeObject(forKey: Keys.lastEpisodeGuid)
  }
}
