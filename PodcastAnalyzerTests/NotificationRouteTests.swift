//
//  NotificationRouteTests.swift
//  PodcastAnalyzerTests
//
//  The page a notification, widget tap or shared link opens.
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Notification route")
struct NotificationRouteTests {

  private func makeManager() throws -> (NotificationNavigationManager, ModelContainer) {
    let container = try ModelContainer(
      for: PodcastInfoModel.self, PodcastEpisodeModel.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
    let info = PodcastInfo(
      title: "節目",
      description: nil,
      episodes: [PodcastEpisodeInfo(title: "第一集", audioURL: "https://example.com/1.mp3")],
      rssUrl: "https://example.com/feed",
      imageURL: "",
      language: "zh-tw"
    )
    container.mainContext.insertPodcast(info)
    try container.mainContext.save()
    let manager = NotificationNavigationManager()
    manager.setModelContainer(container)
    return (manager, container)
  }

  private func target(episode: String, audioURL: String = "") -> NotificationNavigationTarget {
    NotificationNavigationTarget(podcastTitle: "節目", episodeTitle: episode, audioURL: audioURL, imageURL: "")
  }

  @Test("An episode found by title opens in its show's language")
  func storedEpisodeKeepsShowLanguage() throws {
    let (manager, container) = try makeManager()
    withExtendedLifetime(container) {
      let route = manager.episodeRoute(for: target(episode: "第一集"))
      #expect(route.episode.audioURL == "https://example.com/1.mp3")
      #expect(route.podcastLanguage == "zh-tw")
    }
  }

  @Test("An episode that isn't stored still gets a page, built from the link")
  func unknownEpisodeStillRoutes() throws {
    let (manager, container) = try makeManager()
    withExtendedLifetime(container) {
      let route = manager.episodeRoute(
        for: target(episode: "Unknown", audioURL: "https://example.com/new.mp3"))
      #expect(route.episode.title == "Unknown")
      #expect(route.episode.audioURL == "https://example.com/new.mp3")
      #expect(route.podcastLanguage == "zh-tw")
    }
  }
}
