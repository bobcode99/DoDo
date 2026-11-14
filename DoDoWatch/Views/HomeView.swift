//
//  HomeView.swift
//  DoDoWatch
//
//  Up Next as cards: the Play Next queue (QueueItemModel, synced through
//  CloudKit), then the rest of the phone's Up Next as it last pushed it, the
//  suggestions its Home shows. The queue alone was usually empty.
//

import SwiftData
import SwiftUI

struct HomeView: View {
  @Query(sort: \QueueItemModel.position) private var queue: [QueueItemModel]
  @State private var session = WatchSessionManager.shared

  /// Rows on a wrist past this are never scrolled to.
  private static let limit = 10

  private var episodes: [WatchPlayableEpisode] {
    Array(
      Self.merged(queue: queue.map(WatchPlayableEpisode.init(queueItem:)), phoneUpNext: session.upNext)
        .prefix(Self.limit))
  }

  /// Queue first, in queue order, then the phone's list without repeats. The
  /// phone's list already starts with its queue, but CloudKit may be ahead of
  /// or behind the last push, so both are merged rather than either trusted.
  static func merged(queue: [WatchPlayableEpisode], phoneUpNext: [PlaybackEpisode]) -> [WatchPlayableEpisode] {
    var seen = Set(queue.map(\.id))
    let rest = phoneUpNext.compactMap { episode -> WatchPlayableEpisode? in
      guard seen.insert(episode.id).inserted else { return nil }
      return WatchPlayableEpisode(playbackEpisode: episode)
    }
    return queue + rest
  }

  var body: some View {
    List {
      if episodes.isEmpty {
        ContentUnavailableView(
          "Nothing Up Next",
          systemImage: "play.square.stack",
          description: Text("Open DoDo on your iPhone to load Up Next.")
        )
      } else {
        EpisodeRows(episodes: episodes, style: .card)
      }
    }
    .navigationTitle("Home")
    .toolbarTitleDisplayMode(.large)
    .nowPlayingToolbar()
  }
}
