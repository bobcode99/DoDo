//
//  AnalysisRowTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Analysis list rows", .serialized)
struct AnalysisRowTests {
  @Test func rowCarriesTheStoredEpisodeAndShowLanguage() throws {
    let schema = Schema([PodcastInfoModel.self, PodcastEpisodeModel.self])
    let container = try ModelContainer(
      for: schema,
      configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    let show = container.mainContext.insertPodcast(PodcastInfo(
      title: "Show", description: nil,
      episodes: [PodcastEpisodeInfo(title: "E", podcastEpisodeDescription: "notes", guid: "1")],
      rssUrl: "https://example.com/feed.xml", imageURL: "art", language: "zh-tw"))

    let rows = AnalysisRow.make(
      for: [
        AnalysisEntry(podcastTitle: "Show", episodeTitle: "E"),
        AnalysisEntry(podcastTitle: "Show", episodeTitle: "Gone"),
      ],
      podcastByTitle: ["Show": show])

    #expect(rows.map(\.detailRoute.episode.podcastEpisodeDescription) == ["notes", nil])
    #expect(rows.map(\.artworkURL) == ["art", "art"])
    #expect(rows.first?.aiRoute.podcastLanguage == "zh-tw")
  }
}
