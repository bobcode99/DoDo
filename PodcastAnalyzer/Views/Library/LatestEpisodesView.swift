//
//  LatestEpisodesView.swift
//  PodcastAnalyzer
//
//  Latest episodes sub-page in Library.
//

import SwiftData
import SwiftUI

struct LatestEpisodesView: View {
  let viewModel: LibraryViewModel
  @Environment(\.modelContext) private var modelContext
  @State private var searchText = ""

  var body: some View {
    LibraryEpisodeList(episodes: viewModel.latestEpisodes, searchText: searchText) {
      viewModel.refreshLatestEpisodes()
    } emptyState: {
      ContentUnavailableView(
        "No Episodes",
        systemImage: "clock",
        description: Text("Subscribe to podcasts to see latest episodes")
      )
    }
    .refreshable { await viewModel.refreshAllPodcasts() }
    .navigationTitle("Latest Episodes")
    .searchable(text: $searchText, prompt: "Search latest episodes")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .onAppear {
      viewModel.setModelContext(modelContext)
      Task { viewModel.refreshLatestEpisodesIfNeeded() }
    }
    .task {
      // LibraryView's own observer stops while this page covers it.
      for await _ in NotificationCenter.default.notifications(named: .podcastSyncCompleted) {
        viewModel.refreshLatestEpisodes()
      }
    }
  }
}
