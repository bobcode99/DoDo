//
//  NowPlayingPublishingTests.swift
//  PodcastAnalyzerTests
//
//  What DoDo hands the system for the Lock Screen, Control Center and the
//  watch. Nested in the serialized player suite: it sets
//  `AudioManager.shared` state.
//

import Foundation
import NowPlaying
import Testing
@testable import PodcastAnalyzer

extension PlayerInteractionFlowTests {

@MainActor
@Suite("Now Playing publishing")
struct NowPlayingPublishing {

    private let releaseDate = Date(timeIntervalSince1970: 1_800_000_000)

    private func episode() -> PlaybackEpisode {
        PlaybackEpisode(
            id: EpisodeKeyUtils.makeKey(podcastTitle: "Daily Tech", episodeTitle: "Chips"),
            title: "Chips",
            podcastTitle: "Daily Tech",
            audioURL: "https://example.com/chips.mp3",
            imageURL: "https://example.com/chips.jpg",
            episodeDescription: nil,
            pubDate: releaseDate,
            duration: 1800,
            guid: nil
        )
    }

    private func staged(
        _ episode: PlaybackEpisode?,
        playing: Bool = false,
        rate: Float = 1,
        time: TimeInterval = 0,
        duration: TimeInterval = 0,
        buffering: Bool = false,
        interrupted: Bool = false,
        _ body: (AudioManager) throws -> Void
    ) rethrows {
        let manager = AudioManager.shared
        let saved = (manager.currentEpisode, manager.isPlaying, manager.playbackRate, manager.currentTime, manager.duration)
        let savedFlags = (manager.isBuffering, manager.wasPlayingBeforeInterruption)
        defer {
            (manager.currentEpisode, manager.isPlaying, manager.playbackRate, manager.currentTime, manager.duration) = saved
            (manager.isBuffering, manager.wasPlayingBeforeInterruption) = savedFlags
        }
        manager.currentEpisode = episode
        manager.isPlaying = playing
        manager.playbackRate = rate
        manager.currentTime = time
        manager.duration = duration
        manager.isBuffering = buffering
        manager.wasPlayingBeforeInterruption = interrupted
        try body(manager)
    }

    @Test("With no episode loaded, DoDo gives the system nothing to show")
    func nothingLoaded() {
        staged(nil) { manager in
            #expect(manager.content == nil)
            #expect(manager.playbackSnapshot == nil)
        }
    }

    @Test("The card shows the episode, its show, release date and length")
    func contentDescribesEpisode() throws {
        let episode = episode()
        try staged(episode, duration: 1800) { manager in
            let content = try #require(manager.content as? PodcastContent)
            #expect(content.id == episode.id)
            #expect(content.episodeTitle == "Chips")
            #expect(content.showName == "Daily Tech")
            #expect(content.releaseDate == releaseDate)
            #expect(content.type == .audio)
            guard case .finite(let length) = content.duration else {
                Issue.record("expected a finite duration, got \(String(describing: content.duration))")
                return
            }
            #expect(length == 1800)
            #expect(content.artwork != nil)
        }
    }

    @Test("Before the real length loads, the card shows no length rather than zero")
    func unknownLength() throws {
        try staged(episode(), duration: 0) { manager in
            let content = try #require(manager.content as? PodcastContent)
            #expect(content.duration == nil)
        }
    }

    @Test("While playing, the system gets the rate and the position to run the clock from")
    func playingSnapshot() {
        staged(episode(), playing: true, rate: 1.5, time: 42) { manager in
            manager.markNowPlayingPosition()
            #expect(manager.playbackSnapshot == MediaPlaybackSnapshot(
                state: .playing(rate: 1.5), defaultPlaybackRate: 1.5,
                elapsedTime: 42, timestamp: manager.nowPlayingTimestamp))
        }
    }

    @Test("Paused, the card reports paused at the marked position")
    func pausedSnapshot() {
        staged(episode(), playing: false, time: 300) { manager in
            manager.markNowPlayingPosition()
            #expect(manager.playbackSnapshot == MediaPlaybackSnapshot(
                state: .paused, defaultPlaybackRate: 1,
                elapsedTime: 300, timestamp: manager.nowPlayingTimestamp))
        }
    }

    @Test("Waiting on the network, the card shows loading instead of a running clock")
    func bufferingSnapshot() {
        staged(episode(), playing: true, time: 42, buffering: true) { manager in
            manager.markNowPlayingPosition()
            #expect(manager.playbackSnapshot == MediaPlaybackSnapshot(
                state: .buffering, defaultPlaybackRate: 1,
                elapsedTime: 42, timestamp: manager.nowPlayingTimestamp))
        }
    }

    @Test("Paused by a call or Siri, the card says interrupted, not paused")
    func interruptedSnapshot() {
        staged(episode(), playing: false, time: 42, interrupted: true) { manager in
            manager.markNowPlayingPosition()
            #expect(manager.playbackSnapshot == MediaPlaybackSnapshot(
                state: .interrupted, defaultPlaybackRate: 1,
                elapsedTime: 42, timestamp: manager.nowPlayingTimestamp))
        }
    }

    @Test("Clock ticks don't republish: the system extrapolates from the last mark")
    func ticksDoNotRepublish() {
        staged(episode(), playing: true, time: 42) { manager in
            manager.markNowPlayingPosition()
            let marked = manager.playbackSnapshot
            manager.currentTime = 43
            #expect(manager.playbackSnapshot == marked)
        }
    }
}

}

@Suite("Now Playing artwork")
struct NowPlayingArtworkTests {

    @Test("A show without usable cover art sends no artwork")
    func noArtwork() {
        #expect(Artwork.podcastCover(nil) == nil)
        #expect(Artwork.podcastCover("") == nil)
    }

    @Test("Artwork is keyed by its URL, so the same cover isn't fetched twice")
    func keyedByURL() {
        #expect(Artwork.podcastCover("https://example.com/cover.jpg")?.id == "https://example.com/cover.jpg")
    }
}
