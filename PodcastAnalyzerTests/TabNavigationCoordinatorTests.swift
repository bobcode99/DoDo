//
//  TabNavigationCoordinatorTests.swift
//  PodcastAnalyzerTests
//
//  Three-tab navigation on iOS: Home (pushing Settings), Library (pushing
//  Analysis), and Search, with deep links landing on whichever stack is active.
//

import Foundation
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Tab navigation coordinator")
struct TabNavigationCoordinatorTests {

  @Test("Only Home, Library, and Search are top-level tabs")
  func topLevelTabs() {
    #expect(TabIdentifier.allCases == [.home, .library, .search])
  }

  @Test("Deep links push onto the visible tab's stack without touching the others")
  func activeRouterFollowsVisibleTab() {
    let coordinator = TabNavigationCoordinator()
    let episode = PodcastEpisodeInfo(title: "Ep 1", audioURL: "https://example.com/1.mp3")
    let route = EpisodeDetailRoute(
      episode: episode, podcastTitle: "Show", fallbackImageURL: nil, podcastLanguage: "en")

    #expect(coordinator.visibleTab == .home)
    coordinator.activeRouter.push(HomeSettingsDestination())
    coordinator.activeRouter.push(route)
    #expect(coordinator.homeRouter.path.count == 2)
    #expect(coordinator.libraryRouter.path.isEmpty)
    #expect(coordinator.searchRouter.path.isEmpty)

    coordinator.visibleTab = .library
    coordinator.activeRouter.push(LibraryAnalysisRoute())
    coordinator.activeRouter.push(route)
    #expect(coordinator.libraryRouter.path.count == 2)
    #expect(coordinator.homeRouter.path.count == 2)

    coordinator.visibleTab = .search
    coordinator.activeRouter.push(route)
    #expect(coordinator.searchRouter.path.count == 1)
  }
}
