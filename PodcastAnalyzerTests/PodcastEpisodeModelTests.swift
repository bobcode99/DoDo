//
//  PodcastEpisodeModelTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import SQLite3
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Episode rows", .serialized)
struct PodcastEpisodeModelTests {
  private func makeContainer() throws -> ModelContainer {
    let schema = Schema([PodcastInfoModel.self, PodcastEpisodeModel.self])
    return try ModelContainer(
      for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
  }

  private func episode(_ title: String, description: String? = nil) -> PodcastEpisodeInfo {
    PodcastEpisodeInfo(
      title: title, podcastEpisodeDescription: description, audioURL: "https://example.com/\(title).mp3", guid: title)
  }

  private func info(_ episodes: [PodcastEpisodeInfo], show: String = "Show") -> PodcastInfo {
    PodcastInfo(
      title: show, description: "About", episodes: episodes, rssUrl: "https://example.com/\(show).xml",
      imageURL: "art", language: "zh-tw", author: "Host", category: "Business",
      people: [PodcastPerson(name: "Bob", role: "host", group: nil)])
  }

  /// A show the way released versions stored it: no rows, the new columns empty.
  private func insertOldShow(_ info: PodcastInfo, in context: ModelContext) throws -> PodcastInfoModel {
    let show = PodcastInfoModel(podcastInfo: info, lastUpdated: .now)
    show.legacyPodcastInfo = info
    show.hasEpisodeRows = false
    show.feedDescription = nil
    show.feedPeopleJSON = nil
    context.insert(show)
    try context.save()
    return show
  }

  @Test("Migration moves a show into rows, keeps its data, and runs once")
  func migrationKeepsEverything() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let show = try insertOldShow(info([episode("C", description: "third"), episode("B"), episode("A")]), in: context)
    show.hostNames = ["Kept"]

    EpisodeRowMigration.run(in: context)
    EpisodeRowMigration.run(in: context)

    #expect(show.podcastInfo.episodes.map(\.title) == ["C", "B", "A"])
    #expect(show.podcastInfo.episodes.map(\.podcastEpisodeDescription) == ["third", nil, nil])
    #expect(show.podcastInfo.podcastInfoDescription == "About")
    #expect(show.podcastInfo.people.map(\.name) == ["Bob"])
    #expect(show.hostNames == ["Kept"])
    #expect(show.legacyPodcastInfo.episodes.isEmpty)
    #expect(try context.fetchCount(FetchDescriptor<PodcastEpisodeModel>()) == 3)
  }

  @Test("Migration leaves a new show alone")
  func migrationSkipsNewShows() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let show = context.insertPodcast(info([episode("A")]))
    try context.save()

    EpisodeRowMigration.run(in: context)

    #expect(show.podcastInfo.episodes.map(\.title) == ["A"])
  }

  @Test("A refresh keeps the feed's order", arguments: [
    ["D", "C", "B", "A"],       // newest first, one added
    ["C", "B", "A", "D"],       // oldest first, one added
    ["C", "X", "B", "Y", "A"],  // added in between
    ["A", "B", "C"],            // reversed
    ["C", "A"],                 // one dropped
    ["Z"],                      // replaced
    [],
  ])
  func refreshKeepsOrder(titles: [String]) throws {
    let container = try makeContainer()
    let context = container.mainContext
    let show = context.insertPodcast(info(["C", "B", "A"].map { episode($0) }))
    try context.save()

    _ = try show.mergeFeed(info(titles.map { episode($0) }), preservedKeys: [])
    try context.save()

    #expect(show.podcastInfo.episodes.map(\.title) == titles)
    #expect(show.latestEpisodes(2).map(\.title) == Array(titles.prefix(2)))
    #expect(show.episodeCount == titles.count)
  }

  @Test("Adding one episode on top leaves the other rows alone")
  func newEpisodeTouchesOneRow() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let show = context.insertPodcast(info(["B", "A"].map { episode($0) }))
    try context.save()

    _ = try show.mergeFeed(info(["C", "B", "A"].map { episode($0) }), preservedKeys: [])

    #expect(context.insertedModelsArray.count { $0 is PodcastEpisodeModel } == 1)
    #expect(context.changedModelsArray.count { $0 is PodcastEpisodeModel } == 0)
  }

  @Test("Two contexts saving the same new episode leave one row")
  func sameEpisodeFromTwoContexts() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let show = context.insertPodcast(info([episode("A")]))
    try context.save()

    let background = ModelContext(container)
    let sameShow = try #require(try background.fetch(FetchDescriptor<PodcastInfoModel>()).first)
    _ = try sameShow.mergeFeed(info(["B", "A"].map { episode($0) }), preservedKeys: [])
    _ = try show.mergeFeed(info(["B", "A"].map { episode($0) }), preservedKeys: [])
    try background.save()
    try context.save()

    let titles = try ModelContext(container).fetch(FetchDescriptor<PodcastEpisodeModel>()).map(\.title)
    #expect(titles.sorted() == ["A", "B"])
  }

  @Test("Lookups stay inside their show")
  func lookups() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let show = context.insertPodcast(info([episode("Fixed income"), episode("Other", description: "How to FIX it")]))
    context.insertPodcast(info([episode("Fixed too")], show: "Second"))
    try context.save()

    #expect(show.episode(titled: "Other")?.guid == "Other")
    #expect(show.episode(titled: "Fixed too") == nil)
    #expect(show.episodes(titled: ["Other", "Fixed too"]).map(\.title) == ["Other"])
    #expect(show.episodes(matching: "fix").map(\.title) == ["Fixed income", "Other"])
    let found = try #require(try context.podcastEpisode(audioURL: "https://example.com/Fixed too.mp3"))
    #expect(found.podcast.title == "Second")
  }

  @Test("Two episodes sharing a title resolve to the newer one")
  func duplicateTitles() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let show = context.insertPodcast(info(["new", "old"].map { PodcastEpisodeInfo(title: "Same", guid: $0) }))
    try context.save()
    #expect(show.episode(titled: "Same")?.guid == "new")
  }

  @Test("Deleting a show deletes its rows only")
  func deletingShow() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let show = context.insertPodcast(info([episode("A")]))
    context.insertPodcast(info([episode("B")], show: "Second"))
    try context.save()

    context.deletePodcast(show)
    try context.save()

    #expect(try context.fetch(FetchDescriptor<PodcastEpisodeModel>()).map(\.title) == ["B"])
  }
}

// MARK: - Feeds whose GUIDs don't identify an episode

@MainActor
@Suite("Episode identity", .serialized)
struct EpisodeIdentityTests {
  private func feed(_ numbers: [Int], guid: String?) -> PodcastInfo {
    PodcastInfo(
      title: "Show", description: nil,
      episodes: numbers.map {
        PodcastEpisodeInfo(
          title: "Episode \($0)", pubDate: Date(timeIntervalSince1970: Double($0) * 86_400),
          audioURL: "https://example.com/\($0).mp3", guid: guid)
      },
      rssUrl: "https://example.com/feed.xml", imageURL: "", language: "en")
  }

  private func makeContainer() throws -> ModelContainer {
    let schema = Schema([PodcastInfoModel.self, PodcastEpisodeModel.self])
    return try ModelContainer(
      for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
  }

  @Test("Episodes sharing a GUID are all kept, and only the added one is new", arguments: ["same", "", " ", nil])
  func sharedGUID(guid: String?) throws {
    let container = try makeContainer()
    let context = container.mainContext
    let show = context.insertPodcast(feed([3, 2, 1], guid: guid))
    try context.save()
    #expect(show.podcastInfo.episodes.map(\.title) == ["Episode 3", "Episode 2", "Episode 1"])
    #expect(show.episodeCount == 3)

    let new = try show.mergeFeed(feed([4, 3, 2, 1], guid: guid), preservedKeys: []).newEpisodes
    try context.save()
    #expect(new.map(\.title) == ["Episode 4"])
    #expect(show.podcastInfo.episodes.map(\.title) == ["Episode 4", "Episode 3", "Episode 2", "Episode 1"])

    #expect(try show.mergeFeed(feed([4, 3, 2, 1], guid: guid), preservedKeys: []).newEpisodes.isEmpty)
  }

  @Test("The second episode of a feed that reuses its GUID is the only new one")
  func secondEpisodeWithSameGUID() throws {
    let container = try makeContainer()
    let context = container.mainContext
    let show = context.insertPodcast(feed([1], guid: "same"))
    try context.save()

    let new = try show.mergeFeed(feed([2, 1], guid: "same"), preservedKeys: []).newEpisodes
    try context.save()

    #expect(new.map(\.title) == ["Episode 2"])
    #expect(show.podcastInfo.episodes.map(\.title) == ["Episode 2", "Episode 1"])
  }

  @Test("An episode listed twice is stored and counted once")
  func listedTwice() throws {
    let container = try makeContainer()
    let show = container.mainContext.insertPodcast(feed([2, 1, 1], guid: "same"))
    try container.mainContext.save()
    #expect(show.podcastInfo.episodes.map(\.title) == ["Episode 2", "Episode 1"])
    #expect(show.episodeCount == 2)
  }

  @Test("Episodes that differ only in their audio are all kept")
  func differOnlyInAudio() throws {
    let container = try makeContainer()
    let show = PodcastInfo(
      title: "Show", description: nil,
      episodes: (1...2).map { PodcastEpisodeInfo(title: "Daily", audioURL: "https://example.com/\($0).mp3", guid: "same") },
      rssUrl: "https://example.com/feed.xml", imageURL: "", language: "en")
    let stored = container.mainContext.insertPodcast(show)
    try container.mainContext.save()
    #expect(stored.episodeCount == 2)
    #expect(try stored.mergeFeed(show, preservedKeys: []).newEpisodes.isEmpty)
    #expect(stored.episodeCount == 2)
  }

  @Test("A starred episode that left a feed with blank GUIDs is kept")
  func preservesWithBlankGUIDs() {
    let merged = feed([2, 1], guid: "").merging(
      updatedFrom: feed([3, 2], guid: ""), preservedKeys: ["Show\u{1F}Episode 1"])
    #expect(merged.episodes.map(\.title) == ["Episode 3", "Episode 2", "Episode 1"])
  }
}

// MARK: - Upgrading a released library

/// Starts from a store file written by the 1.0.3 model classes: four shows of
/// five episodes, one with blank GUIDs and one with a shared GUID.
@MainActor
@Suite("Upgrade from 1.0.3", .serialized)
struct LibraryUpgradeTests {
  private final class BundleToken {}

  private let store: URL

  init() throws {
    let fixture = try #require(Bundle(for: BundleToken.self).url(forResource: "library-1.0.3", withExtension: "store"))
    store = URL.temporaryDirectory.appending(path: "\(UUID()).store")
    try FileManager.default.copyItem(at: fixture, to: store)
  }

  private func open() throws -> ModelContainer {
    let schema = Schema([
      PodcastInfoModel.self, PodcastEpisodeModel.self, EpisodeDownloadModel.self, EpisodeTranscriptModel.self,
    ])
    return try ModelContainer(
      for: schema, configurations: [ModelConfiguration("local", schema: schema, url: store, cloudKitDatabase: .none)])
  }

  private func show(_ title: String, in context: ModelContext) throws -> PodcastInfoModel {
    try #require(try context.fetch(FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.title == title })).first)
  }

  private func titles(_ show: String, _ numbers: [Int] = [5, 4, 3, 2, 1]) -> [String] {
    numbers.map { "\(show) \($0)" }
  }

  private func feed(_ name: String, _ numbers: [Int]) -> PodcastInfo {
    PodcastInfo(
      title: name, description: nil,
      episodes: numbers.map {
        PodcastEpisodeInfo(title: "\(name) \($0)", audioURL: "https://example.com/\(name)/\($0).mp3", guid: "\(name.lowercased())-\($0)")
      },
      rssUrl: "https://example.com/\(name).xml", imageURL: "", language: "en")
  }

  private func sql(_ statement: String) throws {
    var database: OpaquePointer?
    defer { sqlite3_close(database) }
    try #require(sqlite3_open(store.path, &database) == SQLITE_OK)
    try #require(sqlite3_exec(database, statement, nil, nil, nil) == SQLITE_OK)
  }

  @Test("Every episode and setting arrives")
  func keepsEverything() throws {
    let container = try open()
    let context = container.mainContext
    EpisodeRowMigration.run(in: context)

    for name in ["Plain", "Blank", "Shared", "Browsed"] {
      let show = try show(name, in: context)
      #expect(show.hasEpisodeRows)
      #expect(show.podcastInfo.episodes.map(\.title) == titles(name))
      #expect(show.podcastInfo.episodes.map(\.duration) == [300, 240, 180, 120, 60])
      #expect(show.podcastInfo.episodes.first?.podcastEpisodeDescription == "About 5")
      #expect(show.episodeCount == 5)
      #expect(show.podcastInfo.podcastInfoDescription == "\(name) description")
      #expect(show.podcastInfo.people.map(\.name) == ["Bob"])
      #expect(show.hostNames == ["Kept"])
      #expect(show.httpCacheHeader == "etag")
      #expect(show.isSubscribed == (name != "Browsed"))
    }
    #expect(try context.fetch(FetchDescriptor<EpisodeDownloadModel>()).map(\.isStarred) == [true])
  }

  @Test("One show that can't be moved doesn't hold back the rest, and loses nothing")
  func oneShowFails() throws {
    _ = try open()  // Adds the new table.
    // Bad JSON, not RAISE: SwiftData takes a constraint error for a `#Unique`
    // conflict, drops the row and reports success.
    try sql("CREATE TRIGGER fail BEFORE INSERT ON ZPODCASTEPISODEMODEL WHEN NEW.ZTITLE = 'Plain 3' BEGIN SELECT json(NEW.ZTITLE); END")
    do {
      let container = try open()
      let context = container.mainContext
      EpisodeRowMigration.run(in: context)
      #expect(try !show("Plain", in: context).hasEpisodeRows)
      for name in ["Blank", "Shared", "Browsed"] {
        #expect(try show(name, in: context).podcastInfo.episodes.map(\.title) == titles(name))
      }
    }

    try sql("DROP TRIGGER fail")
    let container = try open()
    EpisodeRowMigration.run(in: container.mainContext)
    #expect(try show("Plain", in: container.mainContext).podcastInfo.episodes.map(\.title) == titles("Plain"))
  }

  @Test("Refreshing a show that hasn't moved keeps its old episodes, and the next launch doesn't undo it")
  func refreshBeforeMove() throws {
    let container = try open()
    let context = container.mainContext
    let plain = try show("Plain", in: context)

    let new = try plain.mergeFeed(feed("Plain", [6, 5, 4]), preservedKeys: ["Plain\u{1F}Plain 1"]).newEpisodes
    try context.save()
    EpisodeRowMigration.run(in: context)

    #expect(new.map(\.title) == ["Plain 6"])
    #expect(plain.podcastInfo.episodes.map(\.title) == titles("Plain", [6, 5, 4, 1]))
  }

  @Test("A show whose old episodes are unreadable is refilled from its feed without calling them new")
  func unreadableOldEpisodes() throws {
    let container = try open()
    let context = container.mainContext
    let plain = try show("Plain", in: context)
    plain.legacyPodcastInfo = PodcastInfo()
    try context.save()

    EpisodeRowMigration.run(in: context)
    #expect(plain.title == "Plain")
    #expect(plain.httpCacheHeader == nil, "a 304 would leave the show empty")

    let first = try plain.mergeFeed(feed("Plain", [5, 4]), preservedKeys: []).newEpisodes
    let second = try plain.mergeFeed(feed("Plain", [6, 5, 4]), preservedKeys: []).newEpisodes
    #expect(first.isEmpty)
    #expect(second.map(\.title) == ["Plain 6"])
  }

  @Test("A failed read is an error, not an empty show")
  func failedRead() throws {
    let container = try open()
    let context = container.mainContext
    EpisodeRowMigration.run(in: context)
    let plain = try show("Plain", in: context)
    try sql("ALTER TABLE ZPODCASTEPISODEMODEL RENAME TO HIDDEN")

    #expect(throws: (any Error).self) { try plain.mergeFeed(feed("Plain", [6]), preservedKeys: []) }
    #expect(plain.episodeCount == 5)
    #expect(!context.hasChanges)
  }
}
