import Foundation
import MusicKit
import OSLog

/// Apple Music songs in the queue. A song plays in MusicKit's own player, which
/// takes the audio session and shows its own Lock Screen controls, so exactly
/// one of `currentEpisode` and `currentSong` is set while something is loaded.
extension AudioManager {
  func play(song: QueuedSong) {
    playbackStateGeneration &+= 1
    if isPlaying, currentEpisode != nil { postPlaybackPositionUpdate(forceSync: true) }
    songTask?.cancel()
    cleanup()
    // Two sessions would both answer the Lock Screen.
    mediaSession = nil
    wasPlayingBeforeInterruption = false
    endedSleepTimer = nil
    currentEpisode = nil
    currentCaption = ""
    captionSegments = []
    chapters = []
    clearWidgetData()

    currentSong = song
    currentTime = 0
    duration = song.duration
    isPlaying = true
    logger.notice("Playing song: \(song.title, privacy: .public)")

    songTask = Task { [weak self] in
      do {
        try await self?.songPlayer.play(song.song)
      } catch {
        self?.songDidFail(song, error: error)
        return
      }
      guard let self else { return }
      // What the user did while it was starting wins.
      if Task.isCancelled {
        if currentSong == nil { songPlayer.stop() }
        return
      }
      if !isPlaying { songPlayer.pause() }
      await followSong()
    }
  }

  func resumeSong() {
    isPlaying = true
    let id = currentSong?.id
    Task {
      do {
        try await songPlayer.resume()
        // What the user did while it was starting wins.
        if currentSong == nil {
          songPlayer.stop()
        } else if !isPlaying {
          songPlayer.pause()
        }
      } catch {
        guard currentSong?.id == id else { return }
        logger.error("Song resume failed: \(error.localizedDescription, privacy: .public)")
        isPlaying = false
      }
    }
  }

  /// Hands the player back to podcasts.
  func leaveSong() {
    guard currentSong != nil else { return }
    songTask?.cancel()
    songTask = nil
    currentSong = nil
    songPlayer.stop()
  }

  /// MusicKit reports no "song finished" event, so the state is read twice a
  /// second; it also moves the clock and picks up Lock Screen controls.
  private func followSong() async {
    var last = songPlayer.status
    while !Task.isCancelled {
      let status = songPlayer.status
      let time = songPlayer.time
      if status != last {
        logger.info("Song state \(String(describing: last), privacy: .public) → \(String(describing: status), privacy: .public) at \(time)s, heard to \(self.currentTime)s of \(self.duration)s")
        // DoDo's own pause clears `isPlaying` first; that one is no end.
        if isPlaying, Self.songEnded(from: last, to: status, at: time, heard: currentTime, duration: duration) {
          songDidEnd()
          return
        }
        isPlaying = [.playing, .seekingForward, .seekingBackward].contains(status)
        last = status
      }
      if status == .playing { currentTime = time }
      try? await Task.sleep(for: .milliseconds(500))
    }
  }

  /// A queue of one ends by stopping, or by pausing at either end of the song.
  /// Next on the Lock Screen looks the same, and should also move on.
  nonisolated static func songEnded(
    from old: MusicPlayer.PlaybackStatus, to new: MusicPlayer.PlaybackStatus,
    at time: TimeInterval, heard: TimeInterval, duration: TimeInterval
  ) -> Bool {
    guard old == .playing || old == .seekingForward, heard > 1 else { return false }
    switch new {
    case .stopped: return true
    case .paused: return time < 1 || (duration > 0 && time >= duration - 1)
    default: return false
    }
  }

  private func songDidEnd() {
    logger.notice("Song ended: \(self.currentSong?.title ?? "-", privacy: .public), queue \(self.queue.count, privacy: .public)")
    #if os(iOS)
    beginPlaybackBackgroundTask("SongEnded")
    defer { releasePlaybackBackgroundTaskOncePlaying() }
    #endif
    let ended = currentSong?.id
    if !endSleepTimerWithItem() { playNextAutomatically() }
    if currentSong?.id == ended { clearSong() }
  }

  private func songDidFail(_ song: QueuedSong, error: Error) {
    guard currentSong?.id == song.id else { return }
    logger.error("Song failed: \(song.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
    NotificationCenter.default.post(
      name: .audioPlaybackUnavailable,
      object: nil,
      userInfo: [
        "message": String(
          format: .appLocalized("Couldn't play \"%@\" from Apple Music. Check your subscription and connection."),
          song.title),
        "isSong": true,
      ])
    #if os(iOS)
    beginPlaybackBackgroundTask("SongFailed")
    defer { releasePlaybackBackgroundTaskOncePlaying() }
    #endif
    // Paused while it was starting: stay quiet. Other songs would most likely
    // fail the same way; they stay queued.
    if isPlaying { playNextAutomatically(skippingSongs: true) }
    if currentSong != nil { clearSong() }
  }

  private func clearSong() {
    leaveSong()
    isPlaying = false
    currentTime = 0
    duration = 0
  }

  /// The setting was turned off: back to podcasts only.
  func removeSongs() {
    if currentSong != nil { stop() }
    guard queue.contains(where: { $0.episode == nil }) else { return }
    queue.removeAll { $0.episode == nil }
    onQueueChanged()
  }

  func addToQueue(songs: [Song]) {
    // Episodes synced from another device can fill it past the limit.
    let room = max(maxQueueSize - queue.count, 0)
    for song in songs {
      let cover = song.artwork?.url(width: 600, height: 600)?.scheme ?? "none"
      logger.info("Adding song: \(song.title, privacy: .public), cover: \(cover, privacy: .public)")
    }
    if songs.count > room { postQueueFull() }
    queue += songs.prefix(room).map { .song(QueuedSong($0)) }
    onQueueChanged()
  }
}
