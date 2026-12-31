//
//  UpNextListView.swift
//  PodcastAnalyzer
//
//  Created by Bob on 2026/3/14.
//

import SwiftData
import SwiftUI

// MARK: - View

struct UpNextListView: View {
  let viewModel: HomeViewModel

  @Environment(\.modelContext) private var modelContext
  @State private var episodeToDelete: LibraryEpisode?
  @State private var episodeModels: [String: EpisodeDownloadModel] = [:]
  @State private var showTranscribeSheet = false

  // Access singleton directly to determine now-playing without creating a timer
  private var audioManager: AudioManager { .shared }

  // Episodes arrive pre-ordered by HomeViewModel as a single composite-scored list:
  // now-playing pinned at position 0, then everything else by score (which already
  // privileges fresh-from-engaged > in-progress > suggestions).
  private var episodes: [LibraryEpisode] { viewModel.upNextEpisodes }
  private var nowPlayingId: String? { audioManager.currentEpisode?.id }

  var body: some View {
    List {
      ForEach(episodes) { episode in
        episodeRow(episode)
      }
    }
    .listStyle(.plain)
    .onChange(of: episodes, initial: true) {
      episodeModels = LibraryEpisodeActions.batchFetchEpisodeModels(from: modelContext)
    }
    .animation(.default, value: episodes.map(\.id))
    .navigationTitle("Up Next")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      Button("Transcribe Episodes", systemImage: "waveform") { showTranscribeSheet = true }
        .disabled(episodes.isEmpty)
    }
    .sheet(isPresented: $showTranscribeSheet) {
      TranscribeBackfillSheet(
        title: .appLocalized("Up Next"),
        items: episodes.map {
          BatchTranscriptItem(episode: $0.episodeInfo, podcastTitle: $0.podcastTitle, language: $0.language)
        },
        order: .upNext
      )
    }
    .confirmationDialog("Delete Download", item: $episodeToDelete, titleVisibility: .visible) { episode in
      Button("Delete", role: .destructive) {
        LibraryEpisodeActions.deleteDownload(episode, episodeModels: episodeModels, context: modelContext)
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("Are you sure you want to delete this downloaded episode?")
    }
  }

  @ViewBuilder
  private func episodeRow(_ episode: LibraryEpisode) -> some View {
    EpisodeRowView(
      libraryEpisode: episode,
      episodeModel: episodeModels[episode.id],
      onToggleStar: { viewModel.toggleStar(for: episode) },
      onDownload: { LibraryEpisodeActions.downloadEpisode(episode) },
      onDeleteRequested: { episodeToDelete = episode },
      onTogglePlayed: { viewModel.togglePlayed(for: episode) },
      // "Remove from Up Next" means "get this off the list". A queued episode
      // is dequeued and dismissed, or it would come back as a suggestion. The
      // now-playing row can't be removed.
      onRemoveFromUpNext: episode.id == nowPlayingId
        ? nil
        : {
          if let queued = AudioManager.shared.queuedEpisodes.first(where: { $0.id == episode.id }) {
            AudioManager.shared.removeFromQueue(queued)
          }
          viewModel.dismissFromUpNext(episode)
        }
    )
    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
  }
}

// MARK: - Preview

#Preview {
  let viewModel = HomeViewModel()
  viewModel.upNextEpisodes = [
    LibraryEpisode(
      id: "podcast1\u{1F}episode1",
      podcastTitle: "The Swift Podcast",
      imageURL: nil,
      language: "en",
      episodeInfo: PodcastEpisodeInfo(
        title: "Understanding Swift Concurrency",
        podcastEpisodeDescription: "A deep dive into async/await",
        pubDate: Date.now,
        audioURL: "https://example.com/ep1.mp3",
        duration: 1800
      ),
      isStarred: false,
      isDownloaded: false,
      isCompleted: false,
      lastPlaybackPosition: 0,
      savedDuration: 0
    ),
    LibraryEpisode(
      id: "podcast2\u{1F}episode2",
      podcastTitle: "Accidental Tech Podcast",
      imageURL: nil,
      language: "en",
      episodeInfo: PodcastEpisodeInfo(
        title: "M5 MacBook Pro Review",
        podcastEpisodeDescription: "We review the latest hardware",
        pubDate: Date.now.addingTimeInterval(-86400),
        audioURL: "https://example.com/ep2.mp3",
        duration: 5400
      ),
      isStarred: true,
      isDownloaded: true,
      isCompleted: false,
      lastPlaybackPosition: 1200,
      savedDuration: 5400
    )
  ]

  return NavigationStack {
    UpNextListView(viewModel: viewModel)
  }
  .modelContainer(for: PodcastInfoModel.self, inMemory: true)
}
