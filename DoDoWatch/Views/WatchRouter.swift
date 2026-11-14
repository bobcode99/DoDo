//
//  WatchRouter.swift
//  DoDoWatch
//
//  One place that owns navigation: the stack under the root list, the player
//  sheet the corner button opens, and the episode "…" sheet. Lists only ask
//  for these; the root view presents them.
//

import Observation
import SwiftUI

enum WatchRoute: Hashable {
  case home
  case library
  case search
  case saved
  case downloads
  case show(WatchShow)
}

/// A show as its page needs it, whether it came from the library or a search.
struct WatchShow: Hashable {
  let rssUrl: String
  let title: String
  let imageURL: String
}

@MainActor
@Observable
final class WatchRouter {
  static let shared = WatchRouter()

  var path: [WatchRoute] = []
  var isPlayerPresented = false
  /// The episode whose "…" sheet is open.
  var actionsEpisode: WatchPlayableEpisode?

  private init() {}

  /// Picks up wherever this Apple ID left off; the position may have been
  /// written by the iPhone rather than by this watch.
  func play(_ episode: WatchPlayableEpisode) {
    isPlayerPresented = true
    Task {
      let resumeAt = WatchProgressStore.shared.position(for: episode.progressKey)
      await WatchAudioPlayer.shared.play(episode, resumingAt: resumeAt)
    }
  }

  func open(_ show: WatchShow) {
    actionsEpisode = nil
    path.append(.show(show))
  }
}
