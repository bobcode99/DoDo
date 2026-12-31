//
//  LibrarySubpage.swift
//  PodcastAnalyzer
//
//  The page a `LibrarySubpageRoute` leads to: pushed from the Library on iPhone
//  and iPad, picked in the sidebar on the Mac.
//

import SwiftUI

struct LibrarySubpage: View {
  let route: LibrarySubpageRoute
  let viewModel: LibraryViewModel

  var body: some View {
    switch route {
    case .saved:
      SavedEpisodesView(viewModel: viewModel)
    case .downloaded:
      DownloadedPodcastsGridView(viewModel: viewModel)
    case .downloadedPodcast(let podcastTitle):
      DownloadedEpisodesView(viewModel: viewModel, podcastTitle: podcastTitle)
    case .latest:
      LatestEpisodesView(viewModel: viewModel)
    case .downloadingEpisodes:
      ActiveDownloadsView(viewModel: viewModel)
    case .collection(let collection):
      LibraryEpisodeCollectionView(collection: collection, viewModel: viewModel)
    case .analysis:
      AnalysisView()
    }
  }
}
