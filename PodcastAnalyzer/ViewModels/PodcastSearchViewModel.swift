//
//  PodcastSearchViewModel.swift
//  PodcastAnalyzer
//
//  Created by Bob on 2025/12/23.
//

import SwiftUI
import Observation
import OSLog

private let logger = Logger(subsystem: "com.podcast.analyzer", category: "PodcastSearchViewModel")

@MainActor
@Observable
final class PodcastSearchViewModel {
  var searchText = ""
  var podcasts: [Podcast] = []
  /// Episode matches from any show, subscribed or not, listed under the shows.
  var episodes: [ApplePodcastService.TrendingEpisode] = []
  var isLoading = false
  /// The query the results, or the error, are for. It trails `searchText`
  /// until a search lands.
  private(set) var searchedText = ""
  private(set) var errorMessage: String?

  @ObservationIgnored
  private let service: ApplePodcastService

  @ObservationIgnored
  private var searchTask: Task<Void, Never>?

  init(service: ApplePodcastService = ApplePodcastService()) {
    self.service = service
  }

  func performSearch() {
    guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else {
      searchTask?.cancel()
      podcasts = []
      episodes = []
      errorMessage = nil
      isLoading = false
      searchedText = searchText
      return
    }

    // Cancel previous search
    searchTask?.cancel()

    isLoading = true
    podcasts = []
    episodes = []
    errorMessage = nil

    let term = searchText
    let country = DiscoveryRegions.shared.selected
    searchTask = Task {
      // Runs alongside the show search; a failure here only costs the
      // episode section, never the shows.
      async let foundEpisodes = try? service.searchEpisodes(term: term, country: country)
      do {
        let results = try await service.searchPodcasts(term: term, limit: 20, country: country)
        if !Task.isCancelled {
          podcasts = results
        }
      } catch {
        if !Task.isCancelled {
          logger.error("Search error: \(error.localizedDescription, privacy: .public)")
          errorMessage = error.localizedDescription
        }
      }
      let episodeResults = await foundEpisodes ?? []
      if !Task.isCancelled {
        episodes = episodeResults.map(ApplePodcastService.TrendingEpisode.init(searchResult:))
        searchedText = term
        isLoading = false
      }
    }
  }
}
