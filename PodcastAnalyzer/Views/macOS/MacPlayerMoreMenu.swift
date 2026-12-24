//
//  MacPlayerMoreMenu.swift
//  PodcastAnalyzer
//
//  The full player's More menu. A view of its own so download progress
//  redraws the menu and not the whole player.
//

#if os(macOS)
import SwiftUI

struct MacPlayerMoreMenu: View {
  let viewModel: ExpandedPlayerViewModel
  let onOpen: (any Hashable) -> Void

  private var episodeRoute: EpisodeDetailRoute? {
    let navigation = NotificationNavigationManager.shared
    return navigation.nowPlayingTarget.map(navigation.episodeRoute(for:))
  }

  var body: some View {
    Menu {
      Button("Go to Episode", systemImage: "info.circle") {
        if let episodeRoute { onOpen(episodeRoute) }
      }
      Button("Show Transcript", systemImage: "captions.bubble") {
        guard let route = episodeRoute else { return }
        onOpen(EpisodeTranscriptRoute(
          episode: route.episode,
          podcastTitle: route.podcastTitle,
          fallbackImageURL: route.fallbackImageURL,
          podcastLanguage: route.podcastLanguage
        ))
      }
      if let podcast = viewModel.podcastModel {
        Button("Go to Show", systemImage: "square.stack") {
          onOpen(PodcastBrowseRoute(podcastModel: podcast))
        }
      }

      Divider()

      Button(action: viewModel.toggleStar) {
        Label(
          viewModel.isStarred ? "Unstar" : "Star",
          systemImage: viewModel.isStarred ? "star.fill" : "star"
        )
      }
      Button(action: viewModel.togglePlayed) {
        Label(
          viewModel.isCompleted ? "Mark as Unplayed" : "Mark as Played",
          systemImage: viewModel.isCompleted ? "circle" : "checkmark.circle"
        )
      }
      switch viewModel.downloadState {
      case .notDownloaded:
        Button("Download Episode", systemImage: "arrow.down.circle", action: viewModel.startDownload)
      case .downloading:
        Button("Cancel Download", systemImage: "xmark.circle", action: viewModel.cancelDownload)
      case .failed:
        Button("Retry Download", systemImage: "arrow.clockwise", action: viewModel.startDownload)
      case .finishing, .downloaded:
        EmptyView()
      }

      Divider()

      Button(action: viewModel.shareEpisode) {
        Label("Share Episode", systemImage: "square.and.arrow.up")
      }
    } label: {
      Label("More", systemImage: "ellipsis.circle")
        .labelStyle(.iconOnly)
        .font(.title3)
        .foregroundStyle(.secondary)
    }
    .menuStyle(.borderlessButton)
    .frame(width: 32)
    .help("More")
  }
}
#endif
