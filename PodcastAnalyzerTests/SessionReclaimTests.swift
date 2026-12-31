//
//  SessionReclaimTests.swift
//  PodcastAnalyzerTests
//
//  Trading the background mixable audio session back for an ordinary podcast
//  session once the app comes to the foreground. Nested in the serialized
//  player suite because it touches `AudioManager.shared` and `AVAudioSession`.
//

#if os(iOS)
import AVFoundation
import Foundation
import MusicKit
import Testing
@testable import PodcastAnalyzer

extension PlayerInteractionFlowTests {
  @MainActor
  @Suite("Reclaiming a mixable audio session")
  struct SessionReclaimTests {
    private let manager = AudioManager.shared

    private func song() throws -> Song {
      let json = """
        {"id": "1", "type": "songs", "attributes": {"name": "Song", "artistName": "Artist",
        "albumName": "Album", "genreNames": [], "durationInMillis": 200000,
        "url": "https://music.apple.com/us/song/1", "hasLyrics": false,
        "artwork": {"width": 600, "height": 600, "url": "https://example.com/{w}x{h}.jpg"},
        "playParams": {"id": "1", "kind": "song"}}}
        """
      return try JSONDecoder().decode(Song.self, from: Data(json.utf8))
    }

    private func episode() -> PlaybackEpisode {
      PlaybackEpisode(
        id: EpisodeKeyUtils.makeKey(podcastTitle: "Song Show", episodeTitle: "B"),
        title: "B", podcastTitle: "Song Show", audioURL: "https://example.com/B.mp3", duration: 1800)
    }

    private func wait(_ what: Comment, until condition: () -> Bool) async throws {
      for _ in 0..<150 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(20))
      }
      Issue.record("never happened: \(what)")
    }

    @Test("Only a playing episode on a mixable session reclaims the ordinary session")
    func reclaimsMixableSessionForPlayingEpisode() async throws {
      let session = AVAudioSession.sharedInstance()
      let previousEpisode = manager.currentEpisode
      let previousSong = manager.currentSong
      let previousTime = manager.currentTime
      let previousDuration = manager.duration
      let previousPlaying = manager.isPlaying
      let previousQueue = manager.queue
      let previousCoordinator = PlaybackStateCoordinator.shared
      PlaybackStateCoordinator.shared = nil
      manager.stop()
      manager.queue = []
      defer {
        manager.stop()
        manager.setupAudioSession()
        manager.currentEpisode = previousEpisode
        manager.currentSong = previousSong
        manager.currentTime = previousTime
        manager.duration = previousDuration
        manager.isPlaying = previousPlaying
        manager.queue = previousQueue
        PlaybackStateCoordinator.shared = previousCoordinator
      }

      try session.setCategory(.playback, mode: .spokenAudio, options: .mixWithOthers)
      #expect(session.categoryOptions.contains(.mixWithOthers))

      // Nothing loaded: leave the session alone.
      manager.currentEpisode = nil
      manager.currentSong = nil
      manager.isPlaying = true
      manager.mediaSession = nil
      manager.reclaimMixableAudioSession()
      #expect(manager.mediaSession == nil)
      #expect(session.categoryOptions.contains(.mixWithOthers))

      // Paused episode: leave the session alone.
      manager.currentEpisode = episode()
      manager.isPlaying = false
      manager.reclaimMixableAudioSession()
      #expect(manager.mediaSession == nil)
      #expect(session.categoryOptions.contains(.mixWithOthers))

      // Song loaded: leave the session alone.
      manager.currentSong = QueuedSong(try song())
      manager.isPlaying = true
      manager.reclaimMixableAudioSession()
      #expect(manager.mediaSession == nil)
      #expect(session.categoryOptions.contains(.mixWithOthers))

      // Ordinary session already: no redundant claim.
      try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
      #expect(!session.categoryOptions.contains(.mixWithOthers))
      manager.currentSong = nil
      manager.reclaimMixableAudioSession()
      #expect(manager.mediaSession == nil)

      // Playing episode on the mixable fallback: reclaim session and Now Playing.
      try session.setCategory(.playback, mode: .spokenAudio, options: .mixWithOthers)
      #expect(session.categoryOptions.contains(.mixWithOthers))
      manager.reclaimMixableAudioSession()
      try await wait("the mixable option is cleared") {
        !session.categoryOptions.contains(.mixWithOthers)
      }
      #expect(manager.mediaSession != nil)
    }
  }
}
#endif
