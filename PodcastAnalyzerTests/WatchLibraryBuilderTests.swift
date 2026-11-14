//
//  WatchLibraryBuilderTests.swift
//  PodcastAnalyzerTests
//
//  What the phone tells the Apple Watch to keep downloaded.
//

#if os(iOS)

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Apple Watch download list")
struct WatchLibraryBuilderTests {

  @Test("Up Next leads, then each chosen show's newest unplayed, then Saved, each episode once")
  func snapshotOrderAndFilters() throws {
    let schema = Schema([PodcastInfoModel.self, EpisodeDownloadModel.self])
    let container = try ModelContainer(
      for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
    let context = container.mainContext
    let defaults = try #require(UserDefaults(suiteName: "WatchLibraryBuilderTests"))
    defaults.removePersistentDomain(forName: "WatchLibraryBuilderTests")
    defaults.set(1, forKey: WatchLibraryBuilder.Keys.upNextCount)
    defaults.set(true, forKey: WatchLibraryBuilder.Keys.includesSaved)

    let episodes = ["E3", "E2", "E1"].map {
      PodcastEpisodeInfo(title: $0, audioURL: "https://example.com/\($0).mp3")
    }
    let show = PodcastInfoModel(
      podcastInfo: PodcastInfo(
        title: "Show", description: nil, episodes: episodes,
        rssUrl: "https://example.com/feed.xml", imageURL: "", language: "en"),
      lastUpdated: .now, isSubscribed: true)
    show.watchEpisodeCount = 2
    context.insert(show)
    let unchosen = PodcastInfoModel(
      podcastInfo: PodcastInfo(
        title: "Other", description: nil, episodes: [PodcastEpisodeInfo(title: "X", audioURL: "https://example.com/x.mp3")],
        rssUrl: "https://example.com/other.xml", imageURL: "", language: "en"),
      lastUpdated: .now, isSubscribed: true)
    context.insert(unchosen)
    // Newest episode already played: the watch should get the next two instead.
    context.insert(
      EpisodeDownloadModel(episodeTitle: "E3", podcastTitle: "Show", audioURL: "https://example.com/E3.mp3", isCompleted: true))
    context.insert(
      EpisodeDownloadModel(episodeTitle: "Kept", podcastTitle: "Saved Show", audioURL: "https://example.com/k.mp3", isStarred: true))
    // Saved and also in the show's list: must not appear twice.
    context.insert(
      EpisodeDownloadModel(episodeTitle: "E1", podcastTitle: "Show", audioURL: "https://example.com/E1.mp3", isStarred: true))
    try context.save()

    let upNext = [
      PlaybackEpisode(id: "u1", title: "Queued", podcastTitle: "Q", audioURL: "https://example.com/q.mp3"),
      PlaybackEpisode(id: "u2", title: "Second", podcastTitle: "Q", audioURL: "https://example.com/q2.mp3"),
    ]

    let snapshot = WatchLibraryBuilder.snapshot(context: context, upNext: upNext, defaults: defaults)

    #expect(snapshot.downloads.map(\.title) == ["Queued", "E2", "E1", "Kept"])
    #expect(snapshot.showEpisodeCounts == ["https://example.com/feed.xml": 2])
    #expect(Set(snapshot.saved.map(\.title)) == ["Kept", "E1"])
  }
}

#endif
