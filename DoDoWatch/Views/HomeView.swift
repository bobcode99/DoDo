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

#if DEBUG
/// The queue the "Up Next" preview shows. The phone's list stays empty: it
/// only arrives over WatchConnectivity, so the rows come from the queue.
@MainActor
private func previewContainer(queue episodes: [PlaybackEpisode]) -> ModelContainer {
  let container: ModelContainer
  do {
    container = try ModelContainer(
      for: QueueItemModel.self, PlaybackProgressModel.self, WatchDownloadModel.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
  } catch {
    fatalError("Preview container: \(error)")
  }
  for (position, episode) in episodes.enumerated() {
    container.mainContext.insert(QueueItemModel(from: episode, position: position))
  }
  // Half-played, so the preview shows a row's progress as well.
  if let first = episodes.first {
    container.mainContext.insert(PlaybackProgressModel(id: first.id, lastPlaybackPosition: 900, duration: 1800))
  }
  return container
}

#Preview("Up Next") {
  NavigationStack { HomeView() }
    .modelContainer(previewContainer(queue: [
      PlaybackEpisode(
        id: "Gooaye 股癌\u{1F}EP717 | 🦪", title: "EP717 | 🦪", podcastTitle: "Gooaye 股癌",
        audioURL: "https://example.com/ep717.mp3", pubDate: .now.addingTimeInterval(-3_600), duration: 1800),
      PlaybackEpisode(
        id: "游庭皓的財經皓角\u{1F}2026/11/26(四)急漲急跌", title: "2026/11/26(四)急漲急跌",
        podcastTitle: "游庭皓的財經皓角", audioURL: "https://example.com/1126.mp3",
        pubDate: .now.addingTimeInterval(-86_400), duration: 1920),
      PlaybackEpisode(
        id: "The Talk Show\u{1F}Another Demo", title: "Another Demo", podcastTitle: "The Talk Show",
        audioURL: "https://example.com/demo.mp3", pubDate: .now.addingTimeInterval(-3 * 86_400), duration: 3600),
    ]))
}

#Preview("Empty") {
  NavigationStack { HomeView() }
    .modelContainer(previewContainer(queue: []))
}
#endif
