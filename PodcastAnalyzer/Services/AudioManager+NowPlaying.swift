import AppIntents
import AVFoundation
import Foundation
import NowPlaying
import OSLog
import SwiftData
#if os(iOS)
import UIKit
#endif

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
    let state: MediaPlaybackSnapshot.PlaybackState
    if isPlaying {
      state = isBuffering ? .buffering : .playing(rate: playbackRate)
    } else if wasPlayingBeforeInterruption {
      state = .interrupted
    } else {
      state = .paused
    }
    return MediaPlaybackSnapshot(
      state: state,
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
    ] + [starCommand].compactMap(\.self)
  }

  /// Star or unstar from the Lock Screen, Control Center or CarPlay. Reading
  /// the stored row keeps it in step with a star toggled elsewhere in the app.
  private var starCommand: MediaCommand? {
    guard let episode = currentEpisode else { return nil }
    let isStarred = PlaybackStateCoordinator.shared?.episodeModel(for: episode)?.isStarred ?? false
    return .feedback(
      title: String.appLocalized(isStarred ? "Unstar Episode" : "Star Episode"),
      shortTitle: String.appLocalized(isStarred ? "Unstar" : "Star"),
      status: isStarred ? .positive : .neutral
    ) { status in
      self.setCurrentEpisodeStarred(status == .positive)
    }
  }

  func setCurrentEpisodeStarred(_ starred: Bool) {
    guard let episode = currentEpisode,
          let model = PlaybackStateCoordinator.shared?.episodeModel(for: episode, createIfMissing: true),
          model.isStarred != starred
    else { return }
    model.isStarred = starred
    model.modelContext?.saveOrLog()
    #if os(iOS)
    PhoneWatchSession.shared.refreshLibrary()
    #endif
  }

  /// KVO can call back on any thread, so the handler is built in a nonisolated
  /// function: formed in this main-actor type, it would trap off the main thread.
  func observeBuffering() {
    guard let player else { return }
    timeControlObservation = Self.timeControlObservation(of: player) { [weak self] waiting in
      Task { @MainActor in self?.setBuffering(waiting) }
    }
  }

  private nonisolated static func timeControlObservation(
    of player: AVPlayer, onChange: @escaping @Sendable (Bool) -> Void
  ) -> NSKeyValueObservation {
    player.observe(\.timeControlStatus, options: [.initial, .new]) { player, _ in
      onChange(player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
    }
  }

  private func setBuffering(_ waiting: Bool) {
    guard waiting != isBuffering else { return }
    isBuffering = waiting
    // Leaving a stall, the clock restarts from where the audio actually is.
    markNowPlayingPosition()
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

  /// `toSystem` also asks to be the Lock Screen and Control Center player.
  /// The system honors that only from the foreground, so it's for playback
  /// the user starts in the app; launch restore claims the app level alone.
  func claimNowPlaying(toSystem: Bool = false) {
    #if os(iOS)
    let wantsSystem = toSystem && UIApplication.shared.applicationState == .active
    #else
    let wantsSystem = false
    #endif
    let existing = mediaSession
    guard existing == nil || wantsSystem else { return }
    let session = existing ?? MediaSession(self)
    mediaSession = session
    Task {
      if existing == nil {
        do {
          try await session.requestToBecomeApplicationPrimary()
        } catch {
          if mediaSession === session { mediaSession = nil }
          self.logger.error("Now Playing claim failed: \(error.localizedDescription, privacy: .public)")
          return
        }
      }
      #if os(iOS)
      guard wantsSystem, !session.isSystemPrimary else { return }
      do {
        try await session.requestToBecomeSystemPrimary()
      } catch {
        // The system may decline; DoDo stays the app's session either way.
        self.logger.info("System Now Playing request declined: \(error.localizedDescription, privacy: .public)")
      }
      #endif
    }
  }
}
