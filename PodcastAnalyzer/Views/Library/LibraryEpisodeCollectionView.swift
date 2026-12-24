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
  @Environment(\.modelContext) private var modelContext
  @State private var episodes: [LibraryEpisode]?

  var body: some View {
    Group {
      if let episodes {
        LibraryEpisodeList(episodes: episodes, reload: reload) {
          ContentUnavailableView("Nothing Here Yet", systemImage: collection.symbol)
        }
        .refreshable { reload() }
      } else {
        ProgressView()
      }
    }
    .navigationTitle(collection.title)
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    // Every appearance, popping back from an episode included: playing or
    // starring it there changes what belongs here.
    .onAppear {
      viewModel.setModelContext(modelContext)
      Task { reload() }
    }
  }

  private func reload() {
    episodes = viewModel.loadEpisodes(collection)
  }
}
