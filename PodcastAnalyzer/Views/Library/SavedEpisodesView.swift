//
//  SavedEpisodesView.swift
//  PodcastAnalyzer
//
//  Saved (starred) episodes sub-page in Library.
//

import SwiftData
import SwiftUI

struct SavedEpisodesView: View {
  let viewModel: LibraryViewModel
  @Environment(\.modelContext) private var modelContext
  @State private var searchText = ""

  var body: some View {
    LibraryEpisodeList(episodes: viewModel.savedEpisodes, searchText: searchText) {
      viewModel.refreshSavedEpisodes()
    } emptyState: {
      ContentUnavailableView(
        "No Saved Episodes",
        systemImage: "star",
        description: Text("Star episodes to save them here for later")
      )
    }
    .refreshable { viewModel.refreshSavedEpisodes() }
    .navigationTitle("Saved")
    .searchable(text: $searchText, prompt: "Search saved episodes")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .onAppear {
      viewModel.setModelContext(modelContext)
      // Refresh on every appearance — including pop-back from EpisodeDetailView
      // — so stars toggled in the detail view (especially on episodes from
      // unsubscribed podcasts) show up here without an app restart. `.task`
      // doesn't help here because NavigationStack preserves this view's
      // identity across the push, so the task never re-fires on pop-back.
      Task { viewModel.refreshSavedEpisodes() }
    }
  }
}
