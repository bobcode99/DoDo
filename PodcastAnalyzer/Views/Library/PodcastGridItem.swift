//
//  PodcastGridItem.swift
//  PodcastAnalyzer
//
//  Value-type snapshot backing the Library podcast grid.
//

import Foundation

/// Value-type snapshot passed to PodcastGridCell to prevent @Observable observation
/// storms. LibraryView converts [PodcastInfoModel] → [PodcastGridItem] once in
/// applyPodcastsIfChanged(_:), so SwiftUI only tracks the cheap value array, not the
/// live model's episode array.
struct PodcastGridItem: Identifiable, Equatable {
  let id: UUID
  let title: String
  let imageURL: String
  let episodeCount: Int
  let latestEpisodeDate: Date?
  let feedProblem: FeedProblem?

  init(from model: PodcastInfoModel) {
    self.id = model.id
    self.title = model.title
    self.imageURL = model.imageURL
    self.episodeCount = model.episodeCount
    self.latestEpisodeDate = model.latestEpisodeDate
    self.feedProblem = model.feedProblem
  }
}
