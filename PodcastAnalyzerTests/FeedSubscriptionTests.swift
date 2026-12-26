//
//  FeedSubscriptionTests.swift
//  PodcastAnalyzerTests
//
//  Subscribing, refreshing and retitled feeds, read from files on disk.
//

import Foundation
import SwiftData
import Synchronization
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Feed subscription and refresh", .serialized)
struct FeedSubscriptionTests {
  private func makeContainer() throws -> ModelContainer {
    let schema = Schema([
      PodcastInfoModel.self, PodcastEpisodeModel.self, EpisodeDownloadModel.self, EpisodeTranscriptModel.self,
      PlaybackProgressModel.self, SubscribedPodcastModel.self, EpisodeAIAnalysis.self, QueueItemModel.self,
    ])
    return try ModelContainer(
      for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
  }

  private func episode(_ title: String, guid: String? = nil, audio: String? = nil) -> PodcastEpisodeInfo {
    let guid = guid ?? title
    return PodcastEpisodeInfo(title: title, audioURL: audio ?? "https://example.com/\(guid).mp3", guid: guid)
  }

  private func info(_ show: String, url: String, _ episodes: [PodcastEpisodeInfo]) -> PodcastInfo {
    PodcastInfo(
      title: show, description: nil, episodes: episodes, rssUrl: url, imageURL: "", language: "en", category: "")
  }

  private func writeFeed(_ show: String, items: [(title: String, audio: String)], to url: URL) throws {
    let body = items.map {
      "<item><title>\($0.title)</title><guid>\($0.title)</guid><enclosure url=\"\($0.audio)\" type=\"audio/mpeg\"/></item>"
    }.joined()
    try Data("<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>\(show)</title>\(body)</channel></rss>".utf8)
      .write(to: url)
  }

  private func temporaryFeed() -> URL {
    URL.temporaryDirectory.appending(path: "\(UUID().uuidString).xml")
  }

  private func shows(_ context: ModelContext) throws -> [PodcastInfoModel] {
    try context.fetch(FetchDescriptor<PodcastInfoModel>())
  }

  @Test("Subscribing takes over the row a browse stored")
  func subscribeReusesBrowsedRow() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let feed = info("Show", url: "https://example.com/a.xml", [episode("One")])
    context.insertPodcast(feed, isSubscribed: false)

    #expect(try context.subscribe(feed).isNew)
    #expect(try !context.subscribe(feed).isNew)
    #expect(try shows(context).map(\.isSubscribed) == [true])
  }

  @Test("A different show with a followed show's name replaces nothing")
  func subscribeKeepsSameNamedShow() throws {
    let container = try makeContainer()
    let context = container.mainContext
    try context.subscribe(info("News", url: "https://example.com/a.xml", [episode("One")]))

    #expect(throws: ShowTitleTakenError.self) {
      try context.subscribe(info("News", url: "https://example.com/b.xml", [episode("Other")]))
    }
    #expect(try shows(context).map(\.rssUrl) == ["https://example.com/a.xml"])
  }

  @Test("A show whose feed stopped answering follows it to the new address")
  func subscribeMovesFailingShow() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let old = try context.subscribe(info("News", url: "https://example.com/a.xml", [episode("One")])).podcast
    old.feedFailingSince = .now

    try context.subscribe(info("News", url: "https://example.com/b.xml", [episode("Two")]))
    #expect(try shows(context).map(\.rssUrl) == ["https://example.com/b.xml"])
  }

  @Test("Refreshing one show reports new episodes, takes edits and keeps touched episodes")
  func refreshOneShow() async throws {
    let container = try makeContainer()
    let context = container.mainContext
    let file = temporaryFeed()
    defer { try? FileManager.default.removeItem(at: file) }
    let show = "Refresh \(UUID().uuidString)"
    try writeFeed(show, items: [("One", "https://example.com/fixed.mp3"), ("Two", "https://example.com/2.mp3")], to: file)
    let podcast = context.insertPodcast(
      info(show, url: file.absoluteString, [
        episode("One", audio: "https://example.com/broken.mp3"), episode("Starred"), episode("Dropped"),
      ]))
    context.insert(EpisodeDownloadModel(
      episodeTitle: "Starred", podcastTitle: show, audioURL: "https://example.com/Starred.mp3", isStarred: true))
    try context.save()

    let counts = Mutex<[Int]>([])
    let observer = NotificationCenter.default.addObserver(
      forName: .podcastSyncCompleted, object: nil, queue: nil
    ) { @Sendable note in
      guard (note.userInfo?["updatedPodcastTitles"] as? [String])?.contains(show) == true,
        let count = note.userInfo?["newEpisodeCount"] as? Int
      else { return }
      counts.withLock { $0.append(count) }
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    try await BackgroundSyncManager.shared.refresh(podcast)

    let episodes = podcast.podcastInfo.episodes
    #expect(episodes.map(\.title) == ["One", "Two", "Starred"])
    #expect(episodes.first?.audioURL == "https://example.com/fixed.mp3")
    #expect(counts.withLock { $0 } == [1])
  }

  @Test("A retitled show and episode keep their records")
  func retitleMovesRecords() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let url = "https://example.com/a.xml"
    let podcast = context.insertPodcast(info("Old Show", url: url, [episode("Tpyo", guid: "g"), episode("Aged")]))
    let file = URL.temporaryDirectory.appending(path: "Old Show_Tpyo.mp3")
    let renamedFile = URL.temporaryDirectory.appending(path: "New Show_Typo.mp3")
    try Data("audio".utf8).write(to: file)
    defer {
      try? FileManager.default.removeItem(at: file)
      try? FileManager.default.removeItem(at: renamedFile)
    }
    let oldKey = "Old Show\u{1F}Tpyo"
    let newKey = "New Show\u{1F}Typo"
    context.insert(EpisodeDownloadModel(
      episodeTitle: "Tpyo", podcastTitle: "Old Show", audioURL: "a", localAudioPath: file.path,
      lastPlaybackPosition: 42))
    // A record another device's progress already made under the new name.
    context.insert(EpisodeDownloadModel(
      episodeTitle: "Typo", podcastTitle: "New Show", audioURL: "a", isStarred: true))
    context.insert(EpisodeDownloadModel(
      episodeTitle: "Aged", podcastTitle: "Old Show", audioURL: "b", isStarred: true))
    context.insert(PlaybackProgressModel(id: oldKey, lastPlaybackPosition: 42))
    context.insert(QueueItemModel(
      from: PlaybackEpisode(id: oldKey, title: "Tpyo", podcastTitle: "Old Show", audioURL: "a"), position: 0))
    context.insert(EpisodeAIAnalysis(episodeAudioURL: "a", episodeTitle: "Tpyo", podcastTitle: "Old Show"))
    context.insert(EpisodeTranscriptModel(episodeId: oldKey))

    let preserved = context.episodeKeysWithUserData()
    _ = try podcast.mergeFeed(info("New Show", url: url, [episode("Typo", guid: "g")]), preservedKeys: preserved)
    try context.save()

    #expect(podcast.podcastInfo.episodes.map(\.title) == ["Typo", "Aged"])
    let downloads = try context.fetch(FetchDescriptor<EpisodeDownloadModel>(sortBy: [SortDescriptor(\.id)]))
    #expect(downloads.map(\.id) == ["New Show\u{1F}Aged", newKey])
    let moved = try #require(downloads.last)
    #expect(moved.lastPlaybackPosition == 42)
    #expect(moved.isStarred)
    #expect(moved.localAudioPath.map { URL(filePath: $0).lastPathComponent } == renamedFile.lastPathComponent)
    #expect(FileManager.default.fileExists(atPath: renamedFile.path))
    #expect(try context.fetch(FetchDescriptor<PlaybackProgressModel>()).map(\.id) == [newKey])
    #expect(try context.fetch(FetchDescriptor<QueueItemModel>()).map(\.id) == [newKey])
    #expect(try context.fetch(FetchDescriptor<EpisodeAIAnalysis>()).map(\.podcastTitle) == ["New Show"])
    #expect(try context.fetch(FetchDescriptor<EpisodeTranscriptModel>()).map(\.episodeId) == [newKey])
  }

  @Test("Unsubscribing removes every mirrored row, so nothing resubscribes")
  func unsubscribeRemovesDuplicateRows() async throws {
    let container = try makeContainer()
    let context = container.mainContext
    let url = "https://example.com/a.xml"
    let podcast = context.insertPodcast(info("Show", url: url, [episode("One")]))
    context.insert(SubscribedPodcastModel(rssUrl: url, title: "Show"))
    context.insert(SubscribedPodcastModel(rssUrl: url, title: "Show"))
    let coordinator = SubscriptionSyncCoordinator()
    coordinator.setModelContainer(container)

    podcast.isSubscribed = false
    coordinator.sync(from: podcast)
    await coordinator.resubscribeMissingPodcasts()

    #expect(try context.fetchCount(FetchDescriptor<SubscribedPodcastModel>()) == 0)
    #expect(!podcast.isSubscribed)
  }

  @Test("A mirrored feed that fails is not fetched again this launch")
  func deadFeedIsTriedOnce() async throws {
    let container = try makeContainer()
    let context = container.mainContext
    let file = temporaryFeed()
    defer { try? FileManager.default.removeItem(at: file) }
    context.insert(SubscribedPodcastModel(rssUrl: file.absoluteString, title: "Gone"))
    let coordinator = SubscriptionSyncCoordinator()
    coordinator.setModelContainer(container)

    await coordinator.resubscribeMissingPodcasts()
    try writeFeed("Gone", items: [("One", "https://example.com/1.mp3")], to: file)
    await coordinator.resubscribeMissingPodcasts()

    #expect(try shows(context).isEmpty)
  }

  @Test("A pass still waiting on a feed keeps its store")
  func passKeepsItsStore() async throws {
    let file = temporaryFeed()
    defer { try? FileManager.default.removeItem(at: file) }
    try writeFeed("Show", items: [("One", "https://example.com/1.mp3")], to: file)
    let coordinator = SubscriptionSyncCoordinator()
    var container: ModelContainer? = try makeContainer()
    weak let store = container
    container?.mainContext.insert(SubscribedPodcastModel(rssUrl: file.absoluteString, title: "Show"))
    try coordinator.setModelContainer(#require(container))
    container = nil

    // SwiftData traps when a context is used after its container is gone.
    try #require(store != nil)
    await coordinator.resubscribeMissingPodcasts()
    #expect(try store.map { try shows($0.mainContext).map(\.title) } == ["Show"])
  }
}
