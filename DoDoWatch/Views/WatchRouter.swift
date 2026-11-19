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
  var actionsEpisode: WatchPlayableEpisode?

  private init() {}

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
