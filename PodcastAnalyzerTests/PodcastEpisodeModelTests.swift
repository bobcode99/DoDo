//
//  PodcastEpisodeModelTests.swift
//  PodcastAnalyzerTests
//

import Foundation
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

    show.applyPodcastInfo(info(titles.map { episode($0) }))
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

    show.applyPodcastInfo(info(["C", "B", "A"].map { episode($0) }))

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
    sameShow.applyPodcastInfo(info(["B", "A"].map { episode($0) }))
    show.applyPodcastInfo(info(["B", "A"].map { episode($0) }))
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
