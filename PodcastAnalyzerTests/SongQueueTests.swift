//
//  SongQueueTests.swift
//  PodcastAnalyzerTests
//
//  Apple Music songs between podcast episodes. The simulator can't play Apple
//  Music, so a stand-in player reports what MusicKit's would. Nested in the
//  serialized player suite because it drives the shared player.
//

import Foundation
import MusicKit
import SwiftData
import Testing
@testable import PodcastAnalyzer

extension PlayerInteractionFlowTests {
  @MainActor
  @Suite("Songs in the queue")
  struct SongQueueTests {
    private let manager = AudioManager.shared

    private final class FakeSongPlayer: SongPlayer {
      var status: MusicPlayer.PlaybackStatus = .stopped
      var time: TimeInterval = 0
      var played: [String] = []
      var failure: (any Error)?
      var startDelay: Duration = .zero

      func play(_ song: Song) async throws {
        try? await Task.sleep(for: startDelay)
        if let failure { throw failure }
        played.append(song.title)
        time = 0
        status = .playing
      }
      func resume() async throws {
        try? await Task.sleep(for: startDelay)
        status = .playing
      }
      func pause() { status = .paused }
      func stop() { status = .stopped }
    }

    private func song(_ title: String, seconds: Int = 200) throws -> Song {
      let json = """
        {"id": "\(title)", "type": "songs", "attributes": {"name": "\(title)", "artistName": "Artist",
        "albumName": "Album", "genreNames": [], "durationInMillis": \(seconds * 1000),
        "url": "https://music.apple.com/us/song/1", "hasLyrics": false,
        "artwork": {"width": 600, "height": 600, "url": "https://example.com/{w}x{h}.jpg"},
        "playParams": {"id": "\(title)", "kind": "song"}}}
        """
      return try JSONDecoder().decode(Song.self, from: Data(json.utf8))
    }

    private func episode(_ title: String) -> PlaybackEpisode {
      PlaybackEpisode(
        id: EpisodeKeyUtils.makeKey(podcastTitle: "Song Show", episodeTitle: title), title: title,
        podcastTitle: "Song Show", audioURL: "https://example.com/\(title).mp3", duration: 1800)
    }

    private func withFakePlayer(_ body: (FakeSongPlayer) async throws -> Void) async throws {
      let fake = FakeSongPlayer()
      let previousPlayer = manager.songPlayer
      let previousQueue = manager.queue
      let previousCoordinator = PlaybackStateCoordinator.shared
      let previousAutoPlay = UserDefaults.standard.object(forKey: "autoPlayNextEpisode")
      PlaybackStateCoordinator.shared = nil
      UserDefaults.standard.set(false, forKey: "autoPlayNextEpisode")
      manager.stop()
      manager.setSleepTimer(.off)
      manager.queue = []
      manager.songPlayer = fake
      defer {
        manager.stop()
        manager.setSleepTimer(.off)
        manager.songPlayer = previousPlayer
        manager.queue = previousQueue
        PlaybackStateCoordinator.shared = previousCoordinator
        UserDefaults.standard.set(previousAutoPlay, forKey: "autoPlayNextEpisode")
      }
      try await body(fake)
    }

    private func wait(_ what: Comment, until condition: () -> Bool) async throws {
      for _ in 0..<150 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(20))
      }
      Issue.record("never happened: \(what)")
    }

    /// Plays `fake` up to `time` and lets the manager see it.
    private func listen(_ fake: FakeSongPlayer, to time: TimeInterval) async throws {
      try await wait("the song starts") { fake.status == .playing }
      fake.time = time
      try await wait("the clock follows the song") { manager.currentTime == time }
    }

    // MARK: - Handing over

    @Test("Podcast, song, podcast: each end starts the next")
    func handsOverBothWays() async throws {
      try await withFakePlayer { fake in
        let first = episode("A")
        manager.play(episode: first, audioURL: first.audioURL)
        manager.queue = [.song(QueuedSong(try song("Song"))), .episode(episode("B"))]

        manager.handlePlaybackEnded()

        #expect(manager.currentEpisode == nil)
        #expect(manager.currentSong?.title == "Song")
        #expect(manager.player == nil, "the podcast player lets go of the audio")
        #expect(manager.mediaSession == nil, "MusicKit shows its own Lock Screen controls")
        #expect(
          manager.loadLastPlaybackState()?.episode.title != "A",
          "a relaunch doesn't bring the finished episode back")

        try await listen(fake, to: 199.5)
        fake.status = .paused

        try await wait("the next episode starts") { manager.currentEpisode?.title == "B" }
        #expect(manager.currentSong == nil)
        #expect(manager.isPlaying)
        #expect(manager.player != nil)
        #expect(manager.mediaSession != nil)
        #expect(fake.status == .stopped)
        #expect(manager.queue.isEmpty)
      }
    }

    @Test("Songs in a row play one after another, then playback stops")
    func songsInARow() async throws {
      try await withFakePlayer { fake in
        manager.queue = [.song(QueuedSong(try song("One"))), .song(QueuedSong(try song("Two")))]
        manager.playNextInQueue()
        try await listen(fake, to: 199.5)
        fake.status = .stopped
        try await wait("the second song starts") { fake.played == ["One", "Two"] }
        try await listen(fake, to: 199.5)
        fake.status = .stopped
        try await wait("nothing is left") { manager.currentSong == nil }
        #expect(!manager.isPlaying)
      }
    }

    @Test("A song that can't play is skipped for the next episode; other songs stay queued")
    func failedSongFallsBack() async throws {
      try await withFakePlayer { fake in
        fake.failure = URLError(.userAuthenticationRequired)
        manager.queue = [
          .song(QueuedSong(try song("One"))), .song(QueuedSong(try song("Two"))), .episode(episode("B")),
        ]
        manager.playNextInQueue()
        try await wait("the episode starts") { manager.currentEpisode?.title == "B" }
        #expect(manager.queue.map(\.title) == ["Two"])
      }
    }

    @Test("Picking an episode while a song is still starting leaves the song silent")
    func episodeWinsOverStartingSong() async throws {
      try await withFakePlayer { fake in
        fake.startDelay = .milliseconds(200)
        manager.queue = [.song(QueuedSong(try song("Slow")))]
        manager.playNextInQueue()
        let next = episode("B")
        manager.play(episode: next, audioURL: next.audioURL)
        try await wait("the song's start comes in") { fake.played == ["Slow"] }
        try await wait("the song is stopped again") { fake.status == .stopped }
        #expect(manager.currentEpisode?.title == "B")
        #expect(manager.isPlaying)
      }
    }

    @Test("A song that fails after a pause, or with nothing else queued")
    func failedSongEdges() async throws {
      try await withFakePlayer { fake in
        fake.failure = URLError(.notConnectedToInternet)
        fake.startDelay = .milliseconds(400)
        manager.queue = [.song(QueuedSong(try song("Song"))), .episode(episode("B"))]
        manager.playNextInQueue()
        manager.pause()
        try await wait("the song is given up") { manager.currentSong == nil }
        #expect(manager.currentEpisode == nil, "a pause isn't answered with another episode")
        #expect(!manager.isPlaying)

        UserDefaults.standard.set(true, forKey: "autoPlayNextEpisode")
        manager.queue = [.song(QueuedSong(try song("Song")))]
        manager.playNextInQueue()
        // After the host app rebuilt the list for the changed queue.
        try await Task.sleep(for: .milliseconds(200))
        manager.autoPlayCandidates = [episode("Suggested")]
        try await wait("autoplay takes over") { manager.currentEpisode != nil }
      }
    }

    @Test("Pausing in a song's last second is a pause; Play with nothing loaded plays what's queued")
    func pauseAtTheEnd() async throws {
      try await withFakePlayer { fake in
        manager.queue = [.song(QueuedSong(try song("Song"))), .episode(episode("B"))]
        manager.playNextInQueue()
        try await listen(fake, to: 199.5)
        manager.pause()
        try await Task.sleep(for: .milliseconds(700))
        #expect(manager.currentSong?.title == "Song")

        manager.stop()
        manager.resume()
        #expect(manager.currentEpisode?.title == "B")
      }
    }

    @Test("Play and an immediate pause leaves a slow song paused")
    func pauseWhileResuming() async throws {
      try await withFakePlayer { fake in
        manager.queue = [.song(QueuedSong(try song("Song")))]
        manager.playNextInQueue()
        try await listen(fake, to: 60)
        manager.pause()
        fake.startDelay = .milliseconds(200)
        manager.resume()
        manager.pause()
        try await Task.sleep(for: .milliseconds(400))
        #expect(fake.status == .paused)
        #expect(!manager.isPlaying)
      }
    }

    // MARK: - Controls

    @Test("Pause, play and seek reach the song, and pausing doesn't move on")
    func controls() async throws {
      try await withFakePlayer { fake in
        manager.queue = [.song(QueuedSong(try song("Song"))), .episode(episode("B"))]
        manager.playNextInQueue()
        try await listen(fake, to: 60)

        manager.pause()
        #expect(fake.status == .paused)
        manager.seek(to: 0)
        try await Task.sleep(for: .milliseconds(700))
        #expect(manager.currentSong?.title == "Song", "back at the start while paused is not the end")
        #expect(!manager.isPlaying)

        manager.seek(to: 90)
        #expect(fake.time == 90)
        manager.resume()
        #expect(manager.isPlaying)
        try await wait("the song plays on") { fake.status == .playing }

        // From the Lock Screen, straight to MusicKit.
        fake.time = 95
        try await Task.sleep(for: .milliseconds(700))
        fake.status = .paused
        try await wait("the app follows a Lock Screen pause") { !manager.isPlaying }
        #expect(manager.currentSong != nil)
      }
    }

    @Test("A sleep timer for the end of the episode also ends with a song")
    func sleepTimer() async throws {
      try await withFakePlayer { fake in
        manager.queue = [.song(QueuedSong(try song("Song"))), .episode(episode("B"))]
        manager.playNextInQueue()
        manager.setSleepTimer(.endOfEpisode)
        try await listen(fake, to: 199.5)
        fake.status = .paused
        try await wait("the song ends") { manager.currentSong == nil }
        #expect(!manager.isPlaying)
        #expect(manager.queue.map(\.title) == ["B"])
        #expect(manager.sleepTimerOption == .off)
      }
    }

    @Test(
      "What counts as the end of a song",
      arguments: [
        (MusicPlayer.PlaybackStatus.paused, 199.5, 199.0, true),
        (.paused, 0, 199.0, true),
        (.stopped, 0, 60, true),
        (.paused, 60, 60, false),
        (.paused, 0, 0, false),
        (.interrupted, 60, 60, false),
        (.seekingForward, 60, 60, false),
      ])
    func songEnd(status: MusicPlayer.PlaybackStatus, time: Double, heard: Double, ended: Bool) {
      #expect(
        AudioManager.songEnded(from: .playing, to: status, at: time, heard: heard, duration: 200) == ended)
      #expect(!AudioManager.songEnded(from: .paused, to: status, at: time, heard: heard, duration: 200))
    }

    // MARK: - Storage

    @Test("Songs keep their place over a relaunch and stay out of the synced rows")
    func storedApart() async throws {
      try await withFakePlayer { _ in
        let saved = QueuedSongSlot.load()
        defer { QueuedSongSlot.save(saved) }
        let container = try ModelContainer(
          for: Schema([QueueItemModel.self]),
          configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let coordinator = PlaybackStateCoordinator(modelContext: container.mainContext)
        let queue: [QueueItem] = [
          .episode(episode("A")), .song(QueuedSong(try song("One"))), .episode(episode("B")),
          .song(QueuedSong(try song("Two"))),
        ]
        coordinator.writeQueue(queue)

        let restored = coordinator.restoreQueue()
        #expect(restored.map(\.id) == queue.map(\.id))
        #expect(restored.map(\.imageURL) == queue.map(\.imageURL))
        for case (.song(let before), .song(let after)) in zip(queue, restored) {
          #expect(before.song.playParameters != nil)
          #expect(after.song.playParameters == before.song.playParameters, "it can still be played")
        }
        let rows = try container.mainContext.fetch(
          FetchDescriptor<QueueItemModel>(sortBy: [SortDescriptor(\.position)]))
        #expect(rows.map(\.episodeTitle) == ["A", "B"])
        #expect(rows.map(\.position) == [0, 1])
      }
    }

    @Test("Places only podcasts can go see only the episodes")
    func episodesOnly() async throws {
      try await withFakePlayer { _ in
        manager.queue = [.song(QueuedSong(try song("Song"))), .episode(episode("A"))]
        #expect(manager.queuedEpisodes.map(\.title) == ["A"])
        #expect(manager.upNextEpisodes.first?.title == "A")
        #expect(AudioManager.nextPlayableIndex(in: manager.queue, isOffline: true) { _ in true } == 1)

        manager.play(song: QueuedSong(try song("Playing")))
        manager.removeSongs()
        #expect(manager.queue.map(\.title) == ["A"], "turning the setting off leaves a podcast queue")
        #expect(manager.currentSong == nil)
        #expect(!manager.isPlaying)
      }
    }

    @Test("Adding more songs than fit fills the queue and stops")
    func fullQueue() async throws {
      try await withFakePlayer { _ in
        let one = try song("Song")
        manager.addToQueue(songs: Array(repeating: one, count: manager.maxQueueSize + 5))
        #expect(manager.queue.count == manager.maxQueueSize)
        #expect(Set(manager.queue.map(\.id)).count == manager.maxQueueSize, "the same song twice is two rows")

        // Synced episodes can push it past the limit.
        manager.queue.append(.episode(episode("Synced")))
        manager.addToQueue(songs: [one])
        #expect(manager.queue.count == manager.maxQueueSize + 1)
      }
    }
  }
}
