//
//  HomeLengthPickers.swift
//  PodcastAnalyzer
//
//  How much each Home row shows, and how many entries Home asks Apple for in
//  each chart. Home reloads the charts the next time it appears after either
//  chart length changes; the row counts apply at once.
//

import SwiftUI

enum DiscoveryChartLength {
  static let episodesKey = "topEpisodesCount"
  static let showsKey = "topShowsCount"
  /// Each charting episode costs a batched Lookup of its show, so the episode
  /// chart stays shorter than the show chart.
  static let episodeOptions = [10, 25, 50]
  static let showOptions = [25, 50, 100, 200]

  static var episodes: Int { stored(episodesKey, in: episodeOptions) ?? 25 }
  static var shows: Int { stored(showsKey, in: showOptions) ?? 200 }

  private static func stored(_ key: String, in options: [Int]) -> Int? {
    let value = UserDefaults.standard.integer(forKey: key)
    return options.contains(value) ? value : nil
  }
}

struct HomeLengthPickers: View {
  @AppStorage(UpNextCardCount.storageKey) private var upNext = 10
  @AppStorage(TopCategoryCount.storageKey) private var categories = 3
  @AppStorage(DiscoveryChartLength.episodesKey) private var episodes = 25
  @AppStorage(DiscoveryChartLength.showsKey) private var shows = 200

  var body: some View {
    Picker("Number of Up Next Episodes", selection: $upNext) {
      ForEach(UpNextCardCount.options, id: \.self) { Text("\($0)").tag($0) }
    }
    Picker("Number of Top Categories", selection: $categories) {
      ForEach(TopCategoryCount.options, id: \.self) { count in
        if count == 0 { Text("Off").tag(count) } else { Text("\(count)").tag(count) }
      }
    }
    Picker("Number of Top Episodes", selection: $episodes) {
      ForEach(DiscoveryChartLength.episodeOptions, id: \.self) { Text("\($0)").tag($0) }
    }
    Picker("Number of Popular Shows", selection: $shows) {
      ForEach(DiscoveryChartLength.showOptions, id: \.self) { Text("\($0)").tag($0) }
    }
  }
}
