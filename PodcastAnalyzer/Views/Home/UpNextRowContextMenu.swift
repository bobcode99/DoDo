//
//  UpNextRowContextMenu.swift
//  PodcastAnalyzer
//
//  Long-press context menu for a single Up Next / For You card.
//  Constructs the `EpisodeStatusChecker` in its own body so the
//  `DownloadManager.downloadStates` observation registers against this leaf
//  view instead of the parent ScrollView — otherwise every download progress
//  tick would invalidate the entire Home body.
//

import SwiftUI

struct UpNextRowContextMenu: View {
  let episode: LibraryEpisode
  let viewModel: HomeViewModel

  var body: some View {
    let checker = EpisodeStatusChecker(episode: episode)
    let isNowPlaying = AudioManager.shared.currentEpisode?.id == episode.id
    let isQueued = AudioManager.shared.queue.contains { $0.id == episode.id }
    EpisodeMenuActions(
      goToShow: {
        viewModel.findPodcastModel(for: episode.podcastTitle).map { PodcastBrowseRoute(podcastModel: $0) }
      },
      isStarred: episode.isStarred,
      isCompleted: episode.isCompleted,
      downloadState: checker.downloadState,
      audioURL: episode.episodeInfo.audioURL,
      onToggleStar: { viewModel.toggleStar(for: episode) },
      onTogglePlayed: { viewModel.togglePlayed(for: episode) },
      onDownload: {
        DownloadManager.shared.downloadEpisode(
          episode: episode.episodeInfo,
          podcastTitle: episode.podcastTitle,
          language: episode.language
        )
      },
      onCancelDownload: {
        DownloadManager.shared.cancelDownload(
          episodeTitle: episode.episodeInfo.title,
          podcastTitle: episode.podcastTitle
        )
      },
      onDeleteDownload: {
        DownloadManager.shared.deleteDownload(
          episodeTitle: episode.episodeInfo.title,
          podcastTitle: episode.podcastTitle
        )
      },
      onShare: {
        EpisodeSharing.share(
          title: episode.episodeInfo.title,
          guid: episode.episodeInfo.guid,
          audioURL: episode.episodeInfo.audioURL
        )
      },
      onPlayNext: isNowPlaying ? nil : {
        guard let playbackEpisode = PlaybackEpisode(episode) else { return }
        AudioManager.shared.playNext(playbackEpisode)
      },
      onAddToQueue: isNowPlaying || isQueued ? nil : {
        guard let playbackEpisode = PlaybackEpisode(episode) else { return }
        AudioManager.shared.addToQueue(playbackEpisode)
      },
      onRemoveFromQueue: isQueued
        ? {
          guard let playbackEpisode = PlaybackEpisode(episode) else { return }
          AudioManager.shared.removeFromQueue(playbackEpisode)
        }
        : nil,
      // A playing or queued episode stays in Up Next whatever was dismissed.
      onDismissSuggestion: isNowPlaying || isQueued ? nil : { viewModel.dismissFromUpNext(episode) }
    )
  }
}
