import AVFoundation
import Foundation
import OSLog
import WidgetKit

extension AudioManager {
  func resetStaleWidgetPlayState() {
    guard let data = WidgetDataManager.readPlaybackData(), data.isPlaying else { return }
    WidgetDataManager.writePlaybackData(WidgetPlaybackData(
      episodeTitle: data.episodeTitle,
      podcastTitle: data.podcastTitle,
      imageURL: data.imageURL,
      audioURL: data.audioURL,
      currentTime: data.currentTime,
      duration: data.duration,
      isPlaying: false,
      lastUpdated: data.lastUpdated
    ))
    WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
  }

  /// When a paused episode's position was last saved, here or on the device it
  /// was synced from. Nil while playing, when the position is always current.
  var pausedPositionDate: Date? {
    guard !isPlaying, let currentEpisode else { return nil }
    return PlaybackStateCoordinator.shared?.episodeModel(for: currentEpisode)?.progressUpdatedAt
  }

  /// `reload` redraws the widget even though neither the episode nor the play
  /// state changed: after a seek.
  func updateWidgetPlaybackData(positionDate: Date? = nil, reload: Bool = false) {
    guard let episode = currentEpisode else {
      logger.debug("Widget: no current episode — clearing widget data")
      WidgetDataManager.clearPlaybackData()
      if lastWidgetAudioURL != nil {
        WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
        lastWidgetAudioURL = nil
        lastWidgetIsPlaying = nil
      }
      return
    }

    let data = WidgetPlaybackData(
      episodeTitle: episode.title,
      podcastTitle: episode.podcastTitle,
      imageURL: episode.imageURL,
      audioURL: episode.audioURL,
      currentTime: currentTime,
      duration: duration,
      isPlaying: isPlaying,
      lastUpdated: Date(),
      positionDate: positionDate
    )

    WidgetDataManager.writePlaybackData(data)
    #if os(iOS)
    PhoneWatchSession.shared.push(data, force: reload)
    #endif
    logger.debug("Widget: wrote data — episode=\"\(episode.title)\" isPlaying=\(self.isPlaying) progress=\(String(format: "%.1f%%", data.progress * 100))")

    // Only trigger a timeline reload (expensive, budget-limited) when the
    // episode or play/pause state actually changed — not on every 5-second tick
    let episodeChanged = episode.audioURL != lastWidgetAudioURL
    let playStateChanged = isPlaying != lastWidgetIsPlaying
    if reload || episodeChanged || playStateChanged {
      logger.info("Widget: reloading timeline — episodeChanged=\(episodeChanged) playStateChanged=\(playStateChanged) episode=\"\(episode.title)\"")
      WidgetDataManager.cacheArtworkIfNeeded(from: episode.imageURL)
      WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
      lastWidgetAudioURL = episode.audioURL
      lastWidgetIsPlaying = isPlaying
    }
  }

  func clearWidgetData() {
    WidgetDataManager.clearPlaybackData()
    WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
    // stop() has no episode by the time isPlaying flips, so the watch hears it here.
    #if os(iOS)
    PhoneWatchSession.shared.pushCurrentState()
    #endif
  }
}
