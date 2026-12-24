//
//  DownloadedEpisodesView.swift
//  PodcastAnalyzer
//
//  One show's downloaded episodes (Sub-page)
//

import SwiftData
import SwiftUI

struct DownloadedEpisodesView: View {
  let viewModel: LibraryViewModel
  let podcastTitle: String
  @Environment(\.modelContext) private var modelContext
  @State private var searchText = ""

  var body: some View {
    LibraryEpisodeList(
      episodes: viewModel.downloadedEpisodes.filter { $0.podcastTitle == podcastTitle },
      downloading: viewModel.downloadingEpisodes.filter { $0.podcastTitle == podcastTitle },
      searchText: searchText,
      mixesShows: false
    ) {
      await viewModel.refreshDownloadedEpisodes()
    } emptyState: {
      ContentUnavailableView(
        "No Downloads",
        systemImage: "arrow.down.circle",
        description: Text("Downloaded episodes will appear here for offline listening")
      )
    }
    .refreshable { await viewModel.refreshDownloadedEpisodes() }
    .navigationTitle(podcastTitle)
    .searchable(text: $searchText, prompt: "Search downloaded episodes")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    // Every appearance: the episode page can delete the download.
    .onAppear {
      viewModel.setModelContext(modelContext)
      Task { await viewModel.refreshDownloadedEpisodes() }
    }
  }
}
