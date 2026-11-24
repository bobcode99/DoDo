import AppIntents
import AVFoundation
import Foundation
import NowPlaying
import OSLog

extension AudioManager: @MainActor MediaSessionRepresentable {
  var id: String { "DoDo" }

  var content: (any MediaContentRepresentable)? {
    guard let episode = currentEpisode else { return nil }
    var content = PodcastContent(
      id: episode.id,
      episodeTitle: episode.title,
      showName: episode.podcastTitle,
      releaseDate: episode.pubDate,
      type: .audio,
      duration: duration > 0 ? .finite(duration) : nil,
      artwork: Artwork.podcastCover(nowPlayingArtworkURL ?? episode.imageURL)
    )
    content.appEntityIdentifiers = [EntityIdentifier(for: PodcastEpisodeEntity.self, identifier: episode.id)]
    return content
  }

  var playbackSnapshot: MediaPlaybackSnapshot? {
    guard currentEpisode != nil else { return nil }
    return MediaPlaybackSnapshot(
      state: isPlaying ? .playing(rate: playbackRate) : .paused,
      defaultPlaybackRate: playbackRate,
      elapsedTime: nowPlayingElapsed,
      timestamp: nowPlayingTimestamp
    )
  }

  var commands: [MediaCommand] {
    [
      .play {
        #if os(iOS)
        // A car head unit sends Play on connect. If another app's audio is
        // already playing, starting over it is not what the user asked for.
        if AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint {
          throw CancellationError()
        }
        #endif
        self.resume()
      },
      .pause { self.pause() },
      // What a wired headset's button sends; play and pause alone leave it unhandled.
      .togglePlayPause { self.isPlaying ? self.pause() : self.resume() },
      .changePlaybackRate(supported: Formatters.playbackSpeeds) { self.setPlaybackRate($0) },
      .skipForward(preferredIntervals: [skipForwardInterval]) { self.skipForward(seconds: $0) },
      .skipBackward(preferredIntervals: [skipBackwardInterval]) { self.skipBackward(seconds: $0) },
      // AirPods double and triple presses arrive only as next and previous.
      .next { self.skipForward() },
      .previous { self.skipBackward() },
      .seekToPosition { position in
        // Car and Bluetooth head units replay their last known position just
        // after a track change — a seek meant for the previous episode.
        guard Date().timeIntervalSince(self.episodeLoadedAt) > 2 else {
          self.logger.info("Ignoring remote seek right after an episode change")
          return
        }
        self.seek(to: position)
      },
    ]
  }

  func markNowPlayingPosition() {
    nowPlayingElapsed = currentTime
    nowPlayingTimestamp = .now
  }

  /// The system extrapolates elapsed time from the last stamp, so buffering,
  /// a seek that lands late, or a skipped intro leave it wrong until restamped.
  func restampNowPlayingIfDrifted() {
    let expected = nowPlayingElapsed + Date.now.timeIntervalSince(nowPlayingTimestamp) * Double(playbackRate)
    if abs(expected - currentTime) > 1 { markNowPlayingPosition() }
  }

  func claimNowPlaying() {
    guard mediaSession == nil else { return }
    let session = MediaSession(self)
    mediaSession = session
    Task {
      do {
        try await session.requestToBecomeApplicationPrimary()
      } catch {
        if mediaSession === session { mediaSession = nil }
        self.logger.error("Now Playing claim failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }
}
