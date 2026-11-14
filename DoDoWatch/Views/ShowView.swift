//
//  ShowView.swift
//  DoDoWatch
//
//  One show: big artwork, Play for the newest unplayed episode, "…" for
//  Follow / Unfollow and Auto Download, then the episodes. The episode list is
//  not synced (only the subscription pointer is), so the watch fetches the feed
//  itself with the same PodcastRssService the phone uses.
//

import SwiftUI

struct ShowView: View {
  let show: WatchShow

  @State private var router = WatchRouter.shared
  @State private var episodes: [WatchPlayableEpisode] = []
  @State private var loadFailed = false
  @State private var showsActions = false

  /// Enough to scroll on a watch without holding a whole back-catalogue in
  /// memory. The feed is fetched in full either way; this only caps the list.
  private static let episodeLimit = 50

  var body: some View {
    List {
      header
        .listRowBackground(Color.clear)

      if loadFailed {
        ContentUnavailableView {
          Label("Couldn't Load", systemImage: "wifi.exclamationmark")
        } description: {
          Text("Check your connection and try again.")
        } actions: {
          // Without this the only retry is backing out of the screen and
          // re-entering it, since `.task(id:)` will not re-run for the same id.
          Button("Retry") { Task { await load() } }
        }
      } else if episodes.isEmpty {
        ProgressView()
          .frame(maxWidth: .infinity)
      } else {
        EpisodeRows(episodes: episodes, showsArtwork: false)
      }
    }
    .nowPlayingToolbar()
    .sheet(isPresented: $showsActions) {
      ShowActionsSheet(show: show)
    }
    .task(id: show.rssUrl) { await load() }
  }

  private var header: some View {
    VStack(spacing: 8) {
      WatchArtwork(urlString: show.imageURL, size: 110)
      HStack(spacing: 8) {
        Button {
          if let next { router.play(next) }
        } label: {
          Image(systemName: "play.fill")
            .frame(width: 36, height: 36)
            .background(.tint, in: .circle)
        }
        .disabled(episodes.isEmpty)
        .accessibilityLabel("Play Latest Episode")

        Text(show.title)
          .font(.headline)
          .lineLimit(2)
          .frame(maxWidth: .infinity)
          .multilineTextAlignment(.center)

        Button {
          showsActions = true
        } label: {
          Image(systemName: "ellipsis")
            .frame(width: 36, height: 36)
            .background(.gray.opacity(0.35), in: .circle)
        }
        .accessibilityLabel("Show Options")
      }
      .buttonStyle(.plain)
    }
    .frame(maxWidth: .infinity)
  }

  /// What Play starts: the newest episode not yet finished, so a caught-up
  /// listener does not restart last week's.
  private var next: WatchPlayableEpisode? {
    episodes.first { !WatchProgressStore.shared.isCompleted($0.progressKey) } ?? episodes.first
  }

  private func load() async {
    loadFailed = false
    do {
      let info = try await PodcastRssService().fetchPodcast(from: show.rssUrl)
      episodes = info.episodes.prefix(Self.episodeLimit).compactMap {
        // No enclosure in the feed means nothing to play; leave it out.
        WatchPlayableEpisode(episode: $0, podcastTitle: show.title, podcastImageURL: show.imageURL)
      }
    } catch {
      loadFailed = true
    }
  }
}
