import SwiftUI

struct SavedView: View {
  @State private var session = WatchSessionManager.shared

  var body: some View {
    List {
      if session.library.saved.isEmpty {
        ContentUnavailableView(
          "No Saved Episodes",
          systemImage: "bookmark",
          description: Text("Swipe left on an episode and tap … to save it.")
        )
      } else {
        EpisodeRows(episodes: session.library.saved.map(WatchPlayableEpisode.init(playbackEpisode:)))
      }
    }
    .navigationTitle("Saved")
    .toolbarTitleDisplayMode(.large)
    .nowPlayingToolbar()
  }
}
