//
//  PlaybackStartTests.swift
//  PodcastAnalyzerTests
//
//  Where playback starts, and what is saved when it moves or stops. Nested in
//  the serialized player suite: these drive `AudioManager.shared`.
//

import AVFoundation
import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

extension PlayerInteractionFlowTests {

@MainActor
@Suite("Where playback starts and what gets saved")
struct PlaybackStart {

    private let manager = AudioManager.shared

    private func episode(_ title: String, audioURL: String? = nil) -> PlaybackEpisode {
        PlaybackEpisode(
            id: EpisodeKeyUtils.makeKey(podcastTitle: "Start Show", episodeTitle: title),
            title: title,
            podcastTitle: "Start Show",
            audioURL: audioURL ?? "https://example.com/\(title).mp3",
            duration: 1800
        )
    }

    /// Runs `body` on a stopped manager with an empty in-memory store, then
    /// restores the queue and the app's coordinator.
    private func withStore(
        _ body: (PlaybackStateCoordinator, ModelContext) async throws -> Void
    ) async throws {
        let schema = Schema([
            PodcastInfoModel.self, PodcastEpisodeModel.self, EpisodeDownloadModel.self, QueueItemModel.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        let previous = PlaybackStateCoordinator.shared
        let previousQueue = manager.queue
        let previousCandidates = manager.autoPlayCandidates
        manager.restoreLastEpisode()  // spend the one-shot restore
        manager.stop()
        manager.queue = []
        manager.setSleepTimer(.off)
        let coordinator = PlaybackStateCoordinator(modelContext: container.mainContext)
        defer {
            manager.stop()
            manager.queue = previousQueue
            manager.autoPlayCandidates = previousCandidates
            PlaybackStateCoordinator.shared = previous
        }
        try await body(coordinator, container.mainContext)
    }

    @discardableResult
    private func store(
        _ title: String, position: TimeInterval, completed: Bool = false, in context: ModelContext
    ) throws -> EpisodeDownloadModel {
        let model = EpisodeDownloadModel(
            episodeTitle: title, podcastTitle: "Start Show", audioURL: "https://example.com/\(title).mp3",
            lastPlaybackPosition: position, duration: 1800)
        context.insert(model)
        if completed { model.setCompleted(true) }
        try context.save()
        return model
    }

    private func saved(_ title: String) -> TimeInterval {
        PlaybackStateCoordinator.savedPlaybackPosition(podcastTitle: "Start Show", episodeTitle: title)
    }

    private func play(_ episode: PlaybackEpisode, at startTime: TimeInterval? = nil) {
        manager.play(episode: episode, audioURL: episode.audioURL, startTime: startTime)
    }

    @Test("Without a start time, playback resumes the saved position; a finished one starts over")
    func nilStartResumes() async throws {
        try await withStore { _, context in
            try store("Half", position: 600, in: context)
            try store("Done", position: 1795, completed: true, in: context)

            play(episode("Half"))
            #expect(manager.currentTime == 600)

            play(episode("Done"))
            #expect(manager.currentTime == 0)
        }
    }

    private var isStreaming: Bool? {
        (manager.player?.currentItem?.asset as? AVURLAsset).map { !$0.url.isFileURL }
    }

    @Test("A download that finishes during streaming takes over at the next jump or resume")
    func finishedDownloadTakesOver() async throws {
        let file = try chapteredAudioURL()
        let previousRate = manager.playbackRate
        try await withStore { _, _ in
            defer { manager.setPlaybackRate(previousRate) }
            for title in ["Jump", "Resume"] {
                let key = EpisodeKeyUtils.makeKey(podcastTitle: "Start Show", episodeTitle: title)
                defer { DownloadManager.shared.downloadStates[key] = nil }
                play(episode(title), at: 3)
                manager.setPlaybackRate(1.5)
                manager.duration = 60
                #expect(isStreaming == true)
                DownloadManager.shared.downloadStates[key] = .downloaded(localPath: file.path)

                if title == "Jump" {
                    manager.seek(to: 2)
                    #expect(manager.currentTime == 2)
                    #expect(manager.duration == 60, "kept until the file is read")
                } else {
                    manager.pause()
                    #expect(isStreaming == true, "not while paused")
                    manager.resume()
                    #expect(manager.currentTime == 3)
                }
                #expect(isStreaming == false)
                #expect(manager.isPlaying)
                #expect(manager.playbackRate == 1.5)
                #expect(!manager.switchToDownload(), "already there")
            }
        }
    }

    @Test("A jump while paused starts exactly there from the download")
    func jumpWhilePaused() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("Xing".utf8).write(to: file)
        let key = EpisodeKeyUtils.makeKey(podcastTitle: "Start Show", episodeTitle: "Paused")
        defer { DownloadManager.shared.downloadStates[key] = nil }
        try await withStore { _, _ in
            play(episode("Paused"), at: 900)
            manager.duration = 2560
            manager.pause()
            DownloadManager.shared.downloadStates[key] = .downloaded(localPath: file.path)

            manager.seek(to: 600)
            #expect(!manager.isPlaying)
            manager.resume()
            #expect(manager.currentTime == 600)

            // Without a jump of its own, it goes back by what the stream was behind.
            DownloadManager.shared.downloadStates[key] = nil
            manager.stop()
            play(episode("Paused"), at: 900)
            manager.duration = 2560
            manager.pause()
            DownloadManager.shared.downloadStates[key] = .downloaded(localPath: file.path)
            manager.resume()
            #expect(manager.currentTime == 890)
        }
    }

    @Test("Playback moves past music, unless someone jumped to it")
    func skipsMusic() async throws {
        try await withStore { _, _ in
            play(episode("Songs"), at: 100)
            manager.duration = 1800
            manager.musicToSkip = [.init(start: 300, end: 400), .init(start: 600, end: 700)]

            #expect(!manager.skipMusic(from: 100, to: 100.25))
            #expect(manager.skipMusic(from: 299.9, to: 300.15))
            #expect(manager.currentTime == 398.5, "just before the end, so no words are lost")

            manager.seek(to: 595)
            #expect(!manager.skipMusic(from: 599.9, to: 600.15))
        }
    }

    @Test("Short breaks don't split a song, but talk between two jingles does")
    func musicWorthSkipping() {
        let music: [MusicDetectionService.TimeRange] = [
            .init(start: 0, end: 3), .init(start: 100, end: 115), .init(start: 118, end: 130),
            // Eight seconds of talk between two jingles.
            .init(start: 200, end: 206), .init(start: 214, end: 220)
        ]
        #expect(AudioManager.worthSkipping(music) == [
            .init(start: 100, end: 130), .init(start: 200, end: 206), .init(start: 214, end: 220)
        ])
    }

    @Test("Only a varying bitrate makes a stream lag")
    func streamLag() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("cover...Xing....".utf8).write(to: file)
        #expect(AudioManager.streamLag(of: file, duration: 2560) == 10)
        try Data("cover...Info....".utf8).write(to: file)
        #expect(AudioManager.streamLag(of: file, duration: 2560) == 0)
    }

    @Test("A start time on the loaded episode moves there and plays; without one it toggles")
    func explicitStartOnCurrent() async throws {
        try await withStore { _, _ in
            play(episode("A"))

            play(episode("A"), at: 900)
            #expect(manager.isPlaying, "not paused")
            #expect(manager.currentTime == 900)

            play(episode("A"))
            #expect(!manager.isPlaying)

            play(episode("A"), at: 300)
            #expect(manager.isPlaying)
            #expect(manager.currentTime == 300)

            manager.ensurePlaying(episode("A"))
            #expect(manager.isPlaying)
        }
    }

    @Test("Switching episodes saves where the outgoing one was")
    func switchSavesOutgoing() async throws {
        try await withStore { _, _ in
            play(episode("A"))
            manager.currentTime = 123

            play(episode("B"))

            #expect(saved("A") == 123)
        }
    }

    @Test("Marking the playing episode as played survives the pause it causes")
    func markPlayedWhilePlaying() async throws {
        try await withStore { coordinator, _ in
            play(episode("A"), at: 100)
            let model = try #require(coordinator.episodeModel(for: episode("A"), createIfMissing: true))

            manager.pauseIfCurrent(episodeId: model.id)
            model.setCompleted(true)
            model.lastPlaybackPosition = 0
            try await Task.sleep(for: .milliseconds(100))

            #expect(model.isCompleted)
            #expect(model.lastPlaybackPosition == 0)
        }
    }

    @Test("A stored file path or empty URL is replaced by the feed's", arguments: [
        "file:///var/mobile/gone/A.mp3", "",
    ])
    func staleURLUsesFeed(stored: String) async throws {
        try await withStore { _, context in
            context.insertPodcast(PodcastInfo(
                    title: "Start Show", description: nil,
                    episodes: [PodcastEpisodeInfo(title: "A", audioURL: "https://example.com/feed/A.mp3")],
                    rssUrl: "https://example.com/feed.xml", imageURL: "", language: "en"))
            try context.save()

            play(episode("A", audioURL: stored))

            #expect(manager.currentEpisode?.audioURL == "https://example.com/feed/A.mp3")
            #expect(manager.isPlaying)
        }
    }

    @Test("Offline, the queue skips to the first downloaded episode")
    func offlineQueuePick() {
        let queue = [episode("A"), episode("B")].map(QueueItem.episode)
        #expect(AudioManager.nextPlayableIndex(in: queue, isOffline: false) { _ in false } == 0)
        #expect(AudioManager.nextPlayableIndex(in: queue, isOffline: true) { $0.title == "B" } == 1)
        #expect(AudioManager.nextPlayableIndex(in: queue, isOffline: true) { _ in false } == nil)
    }

    @Test("An episode without a transcript shows none of the last one's captions")
    func captionsCleared() async throws {
        try await withStore { _, _ in
            manager.captionSegments = [CaptionSegment(startTime: 0, endTime: 1800, text: "old")]
            manager.currentCaption = "old"

            play(episode("No Transcript"))

            #expect(manager.captionSegments.isEmpty)
            #expect(manager.currentCaption.isEmpty)
        }
    }

    @Test("A feed retry gives way to what was chosen meanwhile")
    func retryDoesNotTakeOver() async throws {
        let feed = URL.temporaryDirectory.appending(path: "retry-\(UUID().uuidString).xml")
        try """
        <?xml version="1.0"?><rss version="2.0"><channel><title>Start Show</title>
        <item><title>A</title><enclosure url="https://example.com/new/A.mp3" type="audio/mpeg" length="1"/></item>
        </channel></rss>
        """.write(to: feed, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: feed) }

        try await withStore { _, context in
            context.insertPodcast(PodcastInfo(
                    title: "Start Show", description: nil, episodes: [],
                    rssUrl: feed.absoluteString, imageURL: "", language: "en"))
            try context.save()
            play(episode("A"))
            manager.feedRefreshRetryEpisodeId = nil

            manager.handlePlaybackFailure(error: URLError(.badServerResponse))
            play(episode("B"))
            try await Task.sleep(for: .seconds(1))

            #expect(manager.currentEpisode?.title == "B")
        }
    }

    @Test("A seek reaches the widget, with or without a player")
    func seekUpdatesWidget() async throws {
        try await withStore { _, _ in
            play(episode("A"))
            manager.pause()
            manager.seek(to: 400)
            #expect(WidgetDataManager.readPlaybackData()?.currentTime == 400)

            manager.cleanup()  // the state after a relaunch: an episode, no player
            manager.seek(to: 500)
            #expect(WidgetDataManager.readPlaybackData()?.currentTime == 500)
        }
    }

    @Test("A queue written earlier is not written again over newer rows; those are read back")
    func queueFlushAndReload() async throws {
        try await withStore { coordinator, context in
            manager.addToQueue(episode("Mine"))
            try await Task.sleep(for: .seconds(1.5))

            // Another device's write, imported.
            try context.delete(model: QueueItemModel.self)
            context.insert(QueueItemModel(from: episode("Theirs"), position: 0))
            context.insert(QueueItemModel(from: episode("Theirs"), position: 1))
            try context.save()

            coordinator.flushQueueWrites(manager.queue)
            #expect(try context.fetch(FetchDescriptor<QueueItemModel>()).count == 2)

            coordinator.reloadQueueIfIdle()
            #expect(manager.queue.map(\.title) == ["Theirs"])
        }
    }

    @Test("Listening from the detail page counts no plays, and pausing near the end doesn't restart")
    func detailPagePlayAndPause() async throws {
        try await withStore { _, context in
            let model = try store("A", position: 100, in: context)
            let detail = EpisodeDetailViewModel(
                episode: PodcastEpisodeInfo(title: "A", audioURL: "https://example.com/A.mp3", duration: 1800),
                podcastTitle: "Start Show", fallbackImageURL: nil)
            detail.setModelContext(context)
            defer { detail.cleanup() }

            detail.playAction()
            #expect(manager.currentTime == 100)
            #expect(model.playCount == 0, "playCount means completed plays")

            manager.currentTime = 1790
            model.setCompleted(true)
            detail.playAction()

            #expect(!manager.isPlaying)
            #expect(manager.currentTime == 1790)
            #expect(model.isCompleted)
        }
    }
}

}
