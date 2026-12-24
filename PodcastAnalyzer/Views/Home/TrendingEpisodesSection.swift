//
//  TrendingEpisodesSection.swift
//  PodcastAnalyzer
//
//  "Top Episodes" horizontal paged carousel powered by Apple's iTunes feeds.
//

import SwiftUI

struct TrendingEpisodesSection: View {
  let viewModel: HomeViewModel

  @AppStorage("showTrendingEpisodes") private var showTrendingEpisodes = true

  @ScaledMetric(relativeTo: .subheadline) private var placeholderHeight: CGFloat = TrendingEpisodesPagedView.baseHeight

  var body: some View {
    if showTrendingEpisodes
        && (!viewModel.trendingEpisodes.isEmpty || viewModel.isLoadingTrendingEpisodes) {
      VStack(alignment: .leading, spacing: 12) {
        HomeSectionHeader(
          title: Text("Top Episodes"),
          isLoading: viewModel.isLoadingTrendingEpisodes,
          route: viewModel.trendingEpisodes.isEmpty ? nil : TrendingEpisodesDestination()
        )

        if viewModel.trendingEpisodes.isEmpty && viewModel.isLoadingTrendingEpisodes {
          HStack {
            Spacer()
            ProgressView()
            Spacer()
          }
          // Same height as TrendingEpisodesPagedView so content below doesn't
          // jump when the episodes land.
          .frame(height: placeholderHeight)
        } else {
          TrendingEpisodesPagedView(
            episodes: Array(viewModel.trendingEpisodes.prefix(12))
          )
        }
      }
    }
  }
}
