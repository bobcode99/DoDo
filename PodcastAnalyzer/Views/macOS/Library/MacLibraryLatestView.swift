//
//  MacLibraryLatestView.swift
//  PodcastAnalyzer
//
//  macOS Library — Latest episodes across subscribed podcasts
//

#if os(macOS)
import SwiftData
import SwiftUI

struct MacLibraryLatestView: View {
  @State private var viewModel = LibraryViewModel(modelContext: nil)
  @Environment(\.modelContext) private var modelContext
  @State private var episodeModels: [String: EpisodeDownloadModel] = [:]

  var body: some View {
    MacLibraryEpisodeListView(
      episodes: viewModel.latestEpisodes,
      emptyTitle: "No Episodes",
      emptySystemImage: "clock",
      emptyDescription: "Subscribe to podcasts to see latest episodes",
      createIfMissing: true,
      modelContext: modelContext,
      episodeModels: $episodeModels,
      onChange: {
        Task { await viewModel.refreshLatestEpisodes() }
      }
    )
    .navigationTitle("Latest Episodes")
    .onAppear {
      viewModel.setModelContext(modelContext)
      episodeModels = LibraryEpisodeActions.batchFetchEpisodeModels(from: modelContext)
      Task { await viewModel.refreshLatestEpisodesIfNeeded() }
    }
    .task {
      for await _ in NotificationCenter.default.notifications(named: .podcastSyncCompleted) {
        await viewModel.refreshLatestEpisodes()
      }
    }
  }
}
#endif
