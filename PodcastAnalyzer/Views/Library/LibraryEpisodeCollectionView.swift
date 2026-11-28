//
//  LibraryEpisodeCollectionView.swift
//  PodcastAnalyzer
//
//  Library's In Progress, Listening History and Transcribed lists.
//

import SwiftData
import SwiftUI

extension LibraryEpisodeCollection {
  var title: LocalizedStringKey {
    switch self {
    case .inProgress: "In Progress"
    case .history: "Listening History"
    case .transcribed: "Transcribed"
    }
  }

  var symbol: String {
    switch self {
    case .inProgress: "play.circle.fill"
    case .history: "clock.arrow.circlepath"
    case .transcribed: "captions.bubble.fill"
    }
  }

  var tint: Color {
    switch self {
    case .inProgress: .orange
    case .history: .indigo
    case .transcribed: .purple
    }
  }
}

struct LibraryEpisodeCollectionView: View {
  let collection: LibraryEpisodeCollection
  let viewModel: LibraryViewModel
  let showEpisodeArtwork: Bool
  @Environment(\.modelContext) private var modelContext
  @State private var episodes: [LibraryEpisode]?
  @State private var episodeModels: [String: EpisodeDownloadModel] = [:]
  @State private var episodeToDelete: LibraryEpisode?

  var body: some View {
    Group {
      if let episodes, !episodes.isEmpty {
        List(episodes) { episode in
          EpisodeRowView(
            libraryEpisode: episode,
            episodeModel: episodeModels[episode.id],
            showArtwork: showEpisodeArtwork,
            onToggleStar: {
              LibraryEpisodeActions.toggleStar(episode, episodeModels: &episodeModels, context: modelContext)
              Task { await reload() }
            },
            onDownload: { LibraryEpisodeActions.downloadEpisode(episode) },
            onDeleteRequested: { episodeToDelete = episode },
            onTogglePlayed: {
              LibraryEpisodeActions.togglePlayed(episode, episodeModels: &episodeModels, context: modelContext)
              Task { await reload() }
            }
          )
          .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
        .listStyle(.plain)
        .refreshable { await reload() }
      } else if episodes == nil {
        ProgressView()
      } else {
        ContentUnavailableView("Nothing Here Yet", systemImage: collection.symbol)
      }
    }
    .navigationTitle(collection.title)
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    // Every appearance, popping back from an episode included: playing or
    // starring it there changes what belongs here.
    .onAppear { Task { await reload() } }
    .confirmationDialog("Delete Download", item: $episodeToDelete, titleVisibility: .visible) { episode in
      Button("Delete", role: .destructive) {
        LibraryEpisodeActions.deleteDownload(episode, episodeModels: episodeModels, context: modelContext)
        Task { await reload() }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("Are you sure you want to delete this downloaded episode?")
    }
  }

  private func reload() async {
    viewModel.setModelContext(modelContext)
    episodeModels = LibraryEpisodeActions.batchFetchEpisodeModels(from: modelContext)
    episodes = await viewModel.loadEpisodes(collection)
  }
}
