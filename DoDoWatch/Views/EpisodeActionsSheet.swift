import SwiftData
import SwiftUI

struct EpisodeActionsSheet: View {
  let episode: WatchPlayableEpisode

  @Environment(\.dismiss) private var dismiss
  @State private var router = WatchRouter.shared
  @State private var session = WatchSessionManager.shared
  @State private var downloader = WatchDownloadManager.shared
  @State private var player = WatchAudioPlayer.shared
  @Query private var downloads: [WatchDownloadModel]
  @Query private var progress: [PlaybackProgressModel]
  @Query private var shows: [SubscribedPodcastModel]

  init(episode: WatchPlayableEpisode) {
    self.episode = episode
    let key = episode.progressKey
    let podcastTitle = episode.podcastTitle
    _downloads = Query(filter: #Predicate<WatchDownloadModel> { $0.id == key })
    _progress = Query(
      filter: #Predicate<PlaybackProgressModel> { $0.id == key }, sort: \.updatedAt, order: .reverse)
    _shows = Query(filter: #Predicate<SubscribedPodcastModel> { $0.title == podcastTitle })
  }

  private var isPlayed: Bool { progress.first?.isCompleted ?? false }
  private var isSaved: Bool { session.isSaved(episode) }

  private var goToShowTarget: WatchShow? {
    guard let podcast = shows.first else { return nil }
    let show = WatchShow(rssUrl: podcast.rssUrl, title: podcast.title, imageURL: podcast.imageURL)
    return router.path.last == .show(show) ? nil : show
  }

  var body: some View {
    List {
      VStack(alignment: .leading, spacing: 2) {
        Text(episode.title)
          .font(.headline)
          .lineLimit(3)
        Text(episode.podcastTitle)
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .listRowBackground(Color.clear)

      downloadRow

      Button {
        session.setSaved(episode, !isSaved)
        dismiss()
      } label: {
        ActionLabel(
          isSaved ? "Unsave Episode" : "Save Episode",
          systemImage: isSaved ? "bookmark.slash" : "bookmark")
      }

      Button {
        if !isPlayed, player.episode?.progressKey == episode.progressKey {
          player.stop()
        }
        WatchProgressStore.shared.setCompleted(id: episode.progressKey, !isPlayed)
        dismiss()
      } label: {
        ActionLabel(
          isPlayed ? "Mark as Unplayed" : "Mark as Played",
          systemImage: isPlayed ? "arrow.uturn.backward.circle" : "checkmark.circle")
      }

      if let goToShowTarget {
        Button {
          router.open(goToShowTarget)
        } label: {
          ActionLabel("Go to Show", systemImage: "square.stack")
        }
      }
    }
  }

  @ViewBuilder
  private var downloadRow: some View {
    if let fraction = downloader.inFlight[episode.progressKey] {
      HStack {
        Text("Downloading")
        Spacer()
        Text(fraction, format: .percent.precision(.fractionLength(0)))
          .foregroundStyle(.secondary)
      }
    } else if !downloads.isEmpty {
      Button(role: .destructive) {
        downloader.delete(id: episode.progressKey)
        dismiss()
      } label: {
        ActionLabel("Remove Download", systemImage: "trash")
      }
    } else {
      Button {
        downloader.download(episode)
        dismiss()
      } label: {
        ActionLabel("Download Episode", systemImage: "arrow.down.circle")
      }
    }
  }
}
