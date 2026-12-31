//
//  ChapterPlaybackTests.swift
//  PodcastAnalyzerTests
//
//  Chapters and the sleep timer on the real player, with a local file that
//  has chapters at 0, 2 and 4 seconds. Nested in the serialized player suite
//  because every test drives `AudioManager.shared`.
//

import Foundation
import Testing

@testable import PodcastAnalyzer

extension PlayerInteractionFlowTests {

@MainActor
@Suite("Chapters and sleep timer during playback")
struct ChapterPlayback {

    private let manager = AudioManager.shared

    /// Plays the chaptered file on a clean manager, then restores it.
    private func whilePlayingChapters(_ body: () async throws -> Void) async throws {
        let previousCoordinator = PlaybackStateCoordinator.shared
        let previousQueue = manager.queue
        let previousRate = manager.playbackRate
        PlaybackStateCoordinator.shared = nil
        manager.stop()
        manager.queue = []
        manager.setSleepTimer(.off)
        manager.setPlaybackRate(1)
        defer {
            manager.stop()
            manager.setSleepTimer(.off)
            manager.setPlaybackRate(previousRate)
            manager.queue = previousQueue
            PlaybackStateCoordinator.shared = previousCoordinator
        }

        let url = try chapteredAudioURL().absoluteString
        let episode = PlaybackEpisode(
            id: EpisodeKeyUtils.makeKey(podcastTitle: "Daily Tech", episodeTitle: "Chapters"),
            title: "Chapters", podcastTitle: "Daily Tech", audioURL: url)
        manager.play(episode: episode, audioURL: url)
        try await wait("chapters to load") { manager.chapters.count == 3 }
        try await body()
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out waiting for \(what)")
    }

    @Test("Choosing a chapter while paused plays it from its start")
    func chooseChapterWhilePaused() async throws {
        try await whilePlayingChapters {
            manager.pause()
            // Long enough ago that a plain resume would step back.
            manager.pausedAt = Date().addingTimeInterval(-7200)

            manager.play(chapter: manager.chapters[1])

            #expect(manager.isPlaying)
            try await wait("the seek to land") { manager.currentTime >= 2 }
            #expect(manager.currentTime < 3)
            #expect(manager.chapters.chapter(at: manager.currentTime)?.title == "台股觀察")
        }
    }

    @Test("End of Chapter pauses where the next chapter starts")
    func endOfChapterPauses() async throws {
        try await whilePlayingChapters {
            manager.setSleepTimer(.endOfChapter)
            try await wait("the chapter to end") { !manager.isPlaying }
            #expect(manager.currentTime >= 2 && manager.currentTime < 2.7)
            #expect(manager.sleepTimerOption == .off)
        }
    }

    @Test("Skipping to a later chapter keeps End of Chapter running")
    func seekKeepsEndOfChapter() async throws {
        try await whilePlayingChapters {
            manager.setSleepTimer(.endOfChapter)
            manager.play(chapter: manager.chapters[1])
            try await wait("the seek to land") { manager.currentTime >= 2.3 }
            #expect(manager.isPlaying)
            #expect(manager.sleepTimerOption == .endOfChapter)
            try await wait("the chapter to end") { !manager.isPlaying }
            #expect(manager.currentTime >= 4 && manager.currentTime < 4.7)
        }
    }

    @Test("Playing on after End of Chapter runs to the end of the next chapter")
    func resumeAfterEndOfChapter() async throws {
        try await whilePlayingChapters {
            // Just short of the boundary, where the clock isn't updated yet
            // when the chapter ends.
            manager.seek(to: 1.9)
            try await wait("the seek to land") { manager.currentTime == 1.9 && manager.seeksInFlight == 0 }
            manager.setSleepTimer(.endOfChapter)
            try await wait("the chapter to end") { !manager.isPlaying }

            manager.resume()
            #expect(manager.sleepTimerOption == .endOfChapter)
            try await wait("the next chapter to end") { !manager.isPlaying }
            #expect(manager.currentTime >= 4 && manager.currentTime < 4.7)
        }
    }

    @Test("End of Chapter in the last chapter stops at the end of the episode")
    func lastChapterEndsWithEpisode() async throws {
        try await whilePlayingChapters {
            manager.queue = [.episode(PlaybackEpisode(id: "B", title: "B", podcastTitle: "Daily Tech", audioURL: "https://example.com/b.mp3"))]
            manager.play(chapter: manager.chapters[2])
            manager.setSleepTimer(.endOfChapter)
            try await wait("the episode to end") { !manager.isPlaying }
            #expect(manager.queue.map(\.title) == ["B"], "the next episode waits")
            #expect(manager.sleepTimerOption == .off)
        }
    }

    @Test("Playing again soon after the timer restarts it and replays the fade")
    func resumeRestartsSleepTimer() async throws {
        try await whilePlayingChapters {
            manager.setSleepTimer(.minutes15)
            manager.sleepTimerRemaining = 0
            manager.triggerSleepTimer()
            #expect(!manager.isPlaying)
            #expect(manager.sleepTimerOption == .off)
            manager.currentTime = 5

            manager.resume()

            #expect(manager.sleepTimerOption == .minutes15)
            #expect(manager.sleepTimerRemaining == 15 * 60)
            try await wait("the rewind to land") { manager.currentTime < 5 }
        }
    }

    @Test("Playing again the next morning does not restart the timer")
    func lateResumeLeavesTimerOff() async throws {
        try await whilePlayingChapters {
            manager.setSleepTimer(.minutes15)
            manager.triggerSleepTimer()
            manager.endedSleepTimer?.date = Date().addingTimeInterval(-6 * 3600)

            manager.resume()

            #expect(manager.sleepTimerOption == .off)
            #expect(manager.isPlaying)
        }
    }

    @Test("Turning the timer off after it ended keeps it off")
    func offForgetsEndedTimer() async throws {
        try await whilePlayingChapters {
            manager.setSleepTimer(.minutes15)
            manager.triggerSleepTimer()
            manager.setSleepTimer(.off)

            manager.resume()

            #expect(manager.sleepTimerOption == .off)
        }
    }
}
}
