//
//  LibraryEpisodeList.swift
//  PodcastAnalyzer
//
//  The episode list behind Saved, Downloaded, Latest and the Library's
//  collections: one set of row actions and one delete confirmation.
//

import SwiftData
import SwiftUI

struct LibraryEpisodeList<EmptyState: View>: View {
  let episodes: [LibraryEpisode]
  /// Transfers in flight, listed above the episodes.
  var downloading: [DownloadingEpisode] = []
  var searchText = ""
  /// False on a page about one show.
  var mixesShows = true
  /// Reloads `episodes` after an action.
  let reload: () async -> Void
  @ViewBuilder let emptyState: EmptyState

  @Environment(\.modelContext) private var modelContext
  @AppStorage("showEpisodeArtwork") private var showEpisodeArtwork = true
  @State private var episodeModels: [String: EpisodeDownloadModel] = [:]
  @State private var episodeToDelete: LibraryEpisode?

  private var matches: [LibraryEpisode] {
    guard !searchText.isEmpty else { return episodes }
    return episodes.filter {
      $0.episodeInfo.title.localizedStandardContains(searchText)
        || $0.podcastTitle.localizedStandardContains(searchText)
    }
  }

  var body: some View {
    let matches = matches
    Group {
      if !matches.isEmpty || !downloading.isEmpty {
        List {
          if !downloading.isEmpty {
            Section {
              ForEach(downloading) { episode in
                DownloadingEpisodeRow(episode: episode)
                  .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
              }
            } header: {
              sectionHeader("Downloading")
            }
          }

          if !matches.isEmpty {
            Section {
              ForEach(matches) { episode in
                row(episode)
                  .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
              }
            } header: {
              if !downloading.isEmpty { sectionHeader("Downloaded") }
            }
          }
        }
        .listStyle(.plain)
      } else if searchText.isEmpty {
        emptyState
      } else {
        ContentUnavailableView.search
      }
    }
    // Every appearance: playing an episode on a pushed screen gives it a row.
    .onAppear(perform: loadModels)
    .onChange(of: episodes.map(\.id)) { loadModels() }
    .confirmationDialog("Delete Download", item: $episodeToDelete, titleVisibility: .visible) { episode in
      Button("Delete", role: .destructive) {
        perform(on: episode) {
          LibraryEpisodeActions.deleteDownload(episode, episodeModels: episodeModels, context: modelContext)
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("Are you sure you want to delete this downloaded episode?")
    }
  }

  private func row(_ episode: LibraryEpisode) -> some View {
    EpisodeRowView(
      libraryEpisode: episode,
      episodeModel: episodeModels[episode.id],
      showArtwork: showEpisodeArtwork,
      mixesShows: mixesShows,
      onToggleStar: {
        perform(on: episode) {
          LibraryEpisodeActions.toggleStar(
            episode, episodeModels: &episodeModels, context: modelContext, createIfMissing: true)
        }
      },
      onDownload: { LibraryEpisodeActions.downloadEpisode(episode) },
      onDeleteRequested: { episodeToDelete = episode },
      onTogglePlayed: {
        perform(on: episode) {
          LibraryEpisodeActions.togglePlayed(
            episode, episodeModels: &episodeModels, context: modelContext, createIfMissing: true)
        }
      }
    )
  }

  private func sectionHeader(_ title: LocalizedStringKey) -> some View {
    Text(title)
      .font(.subheadline)
      .fontWeight(.semibold)
      .foregroundStyle(.primary)
      .textCase(nil)
  }

  private func loadModels() {
    episodeModels = LibraryEpisodeActions.batchFetchEpisodeModels(from: modelContext)
  }

  private func perform(on episode: LibraryEpisode, _ action: () -> Void) {
    // Playing from this list may have stored the episode since the last load,
    // and an action that doesn't know would store it a second time.
    if episodeModels[episode.id] == nil { loadModels() }
    action()
    Task { await reload() }
  }
}
