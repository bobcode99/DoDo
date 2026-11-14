//
//  DownloadsView.swift
//  DoDoWatch
//
//  Episodes held on the watch. These play with no network at all, which is the
//  point of downloading to a watch in the first place. Below them, what the
//  phone's Apple Watch settings still want here, so a pending download is
//  visible rather than silently missing.
//

import SwiftData
import SwiftUI

struct DownloadsView: View {
  @Query(sort: \WatchDownloadModel.downloadedDate, order: .reverse)
  private var downloads: [WatchDownloadModel]
  @State private var session = WatchSessionManager.shared

  private var onWatch: [WatchPlayableEpisode] {
    downloads.map { download in
      WatchPlayableEpisode(
        id: download.id,
        title: download.episodeTitle,
        podcastTitle: download.podcastTitle,
        audioURL: download.audioURL,
        imageURL: download.imageURL,
        localPath: download.localPath
      )
    }
  }

  private var waiting: [WatchPlayableEpisode] {
    let held = Set(downloads.map(\.id))
    return session.library.downloads
      .map(WatchPlayableEpisode.init(playbackEpisode:))
      .filter { !held.contains($0.progressKey) }
  }

  var body: some View {
    List {
      if downloads.isEmpty, waiting.isEmpty {
        ContentUnavailableView(
          "No Downloads",
          systemImage: "arrow.down.circle",
          description: Text("Choose shows in DoDo on your iPhone under Settings, Apple Watch, or download one episode from its … menu.")
        )
      }
      if !downloads.isEmpty {
        Section {
          EpisodeRows(episodes: onWatch)
        }
      }
      if !waiting.isEmpty {
        Section {
          EpisodeRows(episodes: waiting)
        } header: {
          Text("Waiting to Download")
        } footer: {
          Text("These arrive while your watch charges.")
        }
      }
    }
    .navigationTitle("Downloaded")
    .toolbarTitleDisplayMode(.large)
    .nowPlayingToolbar()
  }
}
