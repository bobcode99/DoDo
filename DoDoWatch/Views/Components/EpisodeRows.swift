//
//  EpisodeRows.swift
//  DoDoWatch
//
//  The episode rows every list uses: tap plays and opens the player, swipe
//  left shows "…" for the episode's actions. Played position and downloads
//  are queried here once for the whole list, and stay live as CloudKit or a
//  finishing download changes them.
//

import SwiftData
import SwiftUI

struct EpisodeRows: View {
  let episodes: [WatchPlayableEpisode]
  let style: EpisodeRow.Style
  let showsArtwork: Bool

  @Query private var progress: [PlaybackProgressModel]
  @Query private var downloads: [WatchDownloadModel]
  @State private var router = WatchRouter.shared
  @State private var session = WatchSessionManager.shared
  @State private var downloader = WatchDownloadManager.shared

  init(episodes: [WatchPlayableEpisode], style: EpisodeRow.Style = .row, showsArtwork: Bool = true) {
    self.episodes = episodes
    self.style = style
    self.showsArtwork = showsArtwork
    let keys = episodes.map(\.progressKey)
    _progress = Query(filter: #Predicate<PlaybackProgressModel> { keys.contains($0.id) })
  }

  var body: some View {
    let progressByKey = Dictionary(progress.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let downloaded = Set(downloads.map(\.id))

    ForEach(episodes) { episode in
      let key = episode.progressKey
      Button {
        router.play(episode)
      } label: {
        EpisodeRow(
          episode: episode,
          status: EpisodeStatus(
            position: progressByKey[key]?.lastPlaybackPosition ?? 0,
            duration: progressByKey[key]?.duration ?? 0,
            isPlayed: progressByKey[key]?.isCompleted ?? false,
            isSaved: session.isSaved(episode),
            isDownloaded: downloaded.contains(key),
            downloadFraction: downloader.inFlight[key]
          ),
          style: style,
          showsArtwork: showsArtwork
        )
      }
      .swipeActions(edge: .trailing, allowsFullSwipe: false) {
        Button {
          router.actionsEpisode = episode
        } label: {
          Label("More", systemImage: "ellipsis")
        }
        .tint(Color(white: 0.25))
      }
    }
  }
}
