#if os(iOS)

import Foundation
import SwiftData

@MainActor
enum WatchLibraryBuilder {
  enum Keys {
    static let upNextCount = "watchUpNextEpisodeCount"
    static let includesSaved = "watchIncludesSaved"
  }

  /// Caps on what goes over the wire. An application context holds about
  /// 64 KB, and it also carries Up Next.
  static let savedLimit = 20
  static let downloadLimit = 30

  /// Byte budgets inside that ~64 KB. Over it, `updateApplicationContext`
  /// throws on every push, and the watch stops hearing from the phone at all.
  nonisolated static let libraryBudget = 40_000
  nonisolated static let upNextBudget = 16_000

  /// Halves the lists until the encoded size fits: long tracking-redirect URLs
  /// make the item caps alone no bound.
  nonisolated static func fitted(_ snapshot: WatchLibrarySnapshot, budget: Int = libraryBudget) -> WatchLibrarySnapshot {
    var snapshot = snapshot
    while (try? JSONEncoder().encode(snapshot))?.count ?? 0 > budget,
      !(snapshot.saved.isEmpty && snapshot.downloads.isEmpty)
    {
      snapshot.saved.removeLast((snapshot.saved.count + 1) / 2)
      snapshot.downloads.removeLast((snapshot.downloads.count + 1) / 2)
    }
    return snapshot
  }

  nonisolated static func fitted(_ episodes: [PlaybackEpisode], budget: Int = upNextBudget) -> [PlaybackEpisode] {
    var episodes = episodes
    while (try? JSONEncoder().encode(episodes))?.count ?? 0 > budget, !episodes.isEmpty {
      episodes.removeLast((episodes.count + 1) / 2)
    }
    return episodes
  }

  static func snapshot(
    context: ModelContext, upNext: [PlaybackEpisode], defaults: UserDefaults = .standard
  ) -> WatchLibrarySnapshot {
    let completed = Set(
      ((try? context.fetch(
        FetchDescriptor<EpisodeDownloadModel>(predicate: #Predicate { $0.isCompleted })
      )) ?? []).map(\.id))
    func isUnplayed(_ episode: PlaybackEpisode) -> Bool {
      !completed.contains(key(episode))
    }

    var savedDescriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.isStarred },
      sortBy: [SortDescriptor(\.pubDate, order: .reverse)]
    )
    savedDescriptor.fetchLimit = savedLimit
    let saved = ((try? context.fetch(savedDescriptor)) ?? []).map { model in
      PlaybackEpisode(
        id: model.id, title: model.episodeTitle, podcastTitle: model.podcastTitle,
        audioURL: model.audioURL, imageURL: model.imageURL, pubDate: model.pubDate,
        duration: model.duration > 0 ? Int(model.duration) : nil)
    }

    let shows =
      (try? context.fetch(
        FetchDescriptor<PodcastInfoModel>(
          predicate: #Predicate { $0.isSubscribed && $0.watchEpisodeCount > 0 })
      )) ?? []
    // ponytail: loads each chosen show's whole catalog on the main actor.
    // Fine for the handful of shows a watch holds; move off-main if users
    // start putting dozens of shows on the watch.
    let showEpisodes = shows.flatMap { podcast in
      podcast.podcastInfo.episodes
        .compactMap { episode -> PlaybackEpisode? in
          guard let audioURL = episode.audioURL else { return nil }
          return PlaybackEpisode(
            id: EpisodeKeyUtils.makeKey(podcastTitle: podcast.title, episodeTitle: episode.title), title: episode.title,
            podcastTitle: podcast.title, audioURL: audioURL,
            imageURL: episode.imageURL ?? podcast.imageURL, pubDate: episode.pubDate,
            duration: episode.duration)
        }
        .filter(isUnplayed)
        .prefix(podcast.watchEpisodeCount)
    }

    let upNextCount = defaults.integer(forKey: Keys.upNextCount)
    var candidates = Array(upNext.filter(isUnplayed).prefix(upNextCount)) + showEpisodes
    if defaults.bool(forKey: Keys.includesSaved) {
      candidates += saved.filter(isUnplayed)
    }
    var seen = Set<String>()
    let downloads = candidates.filter { seen.insert(key($0)).inserted }.prefix(downloadLimit).map {
      var episode = $0
      episode.episodeDescription = nil
      return episode
    }

    return WatchLibrarySnapshot(
      saved: saved,
      downloads: downloads,
      showEpisodeCounts: Dictionary(
        shows.map { ($0.rssUrl, $0.watchEpisodeCount) }, uniquingKeysWith: { first, _ in first })
    )
  }

  static func key(_ episode: PlaybackEpisode) -> String {
    EpisodeKeyUtils.makeKey(podcastTitle: episode.podcastTitle, episodeTitle: episode.title)
  }
}

#endif
