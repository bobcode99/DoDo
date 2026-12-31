//
//  AppIntentEntryPointTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

// Nested with the other suites that change `AudioManager.shared`: beside them,
// it can put back an old state while one of them is playing.
extension PlayerInteractionFlowTests {

@MainActor
@Suite("Siri and Shortcuts entry points")
struct AppIntentEntryPointTests {

    private static let feed = "https://example.com/intents.xml"

    private func makeContainer() throws -> ModelContainer {
        let container = try ModelContainer(
            for: Schema([PodcastInfoModel.self, PodcastEpisodeModel.self, EpisodeDownloadModel.self]),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let info = PodcastInfo(
            title: "Intent Show", description: nil,
            episodes: [
                PodcastEpisodeInfo(title: "Latest", audioURL: "https://example.com/latest.mp3"),
                PodcastEpisodeInfo(title: "EP7 Tea and Cake", audioURL: "https://example.com/7.mp3"),
            ],
            rssUrl: Self.feed, imageURL: "", language: "en")
        container.mainContext.insertPodcast(info)
        try container.mainContext.save()
        return container
    }

    @Test("Asking for the show that is already playing leaves it playing")
    func listenToCurrentShow() async throws {
        let container = try makeContainer()
        let player = AudioManager.shared
        let previous = (AppIntentsModelStore.container, player.currentEpisode, player.isPlaying)
        defer {
            (AppIntentsModelStore.container, player.currentEpisode, player.isPlaying) = previous
        }
        let key = EpisodeKeyUtils.makeKey(podcastTitle: "Intent Show", episodeTitle: "Latest")
        AppIntentsModelStore.container = container
        player.currentEpisode = PlaybackEpisode(
            id: key, title: "Latest", podcastTitle: "Intent Show",
            audioURL: "https://example.com/latest.mp3")
        player.isPlaying = true

        let intent = PlayPodcastByNameIntent()
        intent.podcast = try #require(AppIntentsModelStore.subscribedPodcasts().first)
        _ = try await intent.perform()

        #expect(player.isPlaying)
        #expect(player.currentEpisode?.id == key)
    }

    @Test("With nothing playing, the transcript action fails instead of returning a sentence")
    func transcriptWithNothingPlaying() async {
        let player = AudioManager.shared
        let previous = player.currentEpisode
        defer { player.currentEpisode = previous }
        player.currentEpisode = nil

        await #expect(throws: PodcastIntentError.self) {
            _ = try await GetCurrentTranscriptIntent().perform()
        }
    }

    @Test("An episode is found by its title, its show, or both", arguments: [
        ("tea cake", ["EP7 Tea and Cake"]),
        ("EP7 Intent Show", ["EP7 Tea and Cake"]),
        ("EP7IntentShow", []),
        ("Intent Show的最新一集", ["Latest", "EP7 Tea and Cake"]),
        ("Intent Show", ["Latest", "EP7 Tea and Cake"]),
        ("coffee", []),
        // Only part of a word of the show's title, so it doesn't name the show.
        ("tent", []),
    ])
    func searchLibrary(query: String, titles: [String]) throws {
        let container = try makeContainer()
        let player = AudioManager.shared
        let previous = (AppIntentsModelStore.container, player.currentEpisode, player.queue)
        defer { (AppIntentsModelStore.container, player.currentEpisode, player.queue) = previous }
        AppIntentsModelStore.container = container
        player.currentEpisode = nil
        player.queue = []

        #expect(Set(PodcastEpisodeEntity.search(query).map(\.title)) == Set(titles))
    }

    @Test("What's next is the queue; clearing it leaves nothing to skip to")
    func nextAndClear() async throws {
        let player = AudioManager.shared
        let previous = (player.queue, player.autoPlayCandidates)
        defer { (player.queue, player.autoPlayCandidates) = previous }
        player.autoPlayCandidates = []
        player.queue = [.episode(PlaybackEpisode(
            id: "queued", title: "Queued", podcastTitle: "Intent Show",
            audioURL: "https://example.com/queued.mp3"))]

        #expect(player.nextItems.map(\.title) == ["Queued"])
        player.clearQueue()
        #expect(player.nextItems.isEmpty)
        await #expect(throws: PodcastIntentError.self) {
            _ = try await PlayNextEpisodeIntent().perform()
        }
    }

    @Test("Importing needs no view to have set the manager up")
    func importBeforeAnyView() async throws {
        let container = try makeContainer()
        let manager = PodcastImportManager.shared
        defer { manager.dismissImportSheet() }

        // Already subscribed, so no feed is fetched.
        await manager.startImport([Self.feed], into: container).value

        #expect(manager.importResults?.skipped == 1)
    }

    @Test("A playing snapshot goes stale")
    func stalePlayingSnapshot() {
        let data = WidgetPlaybackData(
            episodeTitle: "Ep", podcastTitle: "Show", imageURL: nil, audioURL: nil,
            currentTime: 1, duration: 100, isPlaying: true, lastUpdated: .now)

        #expect(data.isLive(at: data.lastUpdated.addingTimeInterval(10)))
        #expect(!data.isLive(at: data.lastUpdated.addingTimeInterval(7200)))
    }
}
}
