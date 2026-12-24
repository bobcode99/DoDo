//
//  AppIntentEntryPointTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Siri and Shortcuts entry points", .serialized)
struct AppIntentEntryPointTests {

    private static let feed = "https://example.com/intents.xml"

    private func makeContainer() throws -> ModelContainer {
        let container = try ModelContainer(
            for: Schema([PodcastInfoModel.self, PodcastEpisodeModel.self, EpisodeDownloadModel.self]),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let info = PodcastInfo(
            title: "Intent Show", description: nil,
            episodes: [PodcastEpisodeInfo(title: "Latest", audioURL: "https://example.com/latest.mp3")],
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

        var intent = PlayPodcastByNameIntent()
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
