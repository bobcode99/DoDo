//
//  WatchLibraryBuilder.swift
//  PodcastAnalyzer
//
//  Decides what the Apple Watch should hold: the first few Up Next episodes,
//  Saved, and each chosen show's newest episodes, minus anything already
//  played. Built here because the phone already has every feed and the played
//  state; the watch would otherwise fetch each feed itself on a wrist battery.
//

#if os(iOS)

import Foundation
import SwiftData

@MainActor
enum WatchLibraryBuilder {
  /// The two global choices on the Apple Watch settings screen.
  enum Keys {
    static let upNextCount = "watchUpNextEpisodeCount"
    static let includesSaved = "watchIncludesSaved"
  }

  /// Caps on what goes over the wire. An application context holds about
  /// 64 KB, and it also carries Up Next.
  static let savedLimit = 20
  static let downloadLimit = 30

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
    // ponytail: decodes each chosen show's episode blob on the main actor.
    // Fine for the handful of shows a watch holds; move off-main if users
    // start putting dozens of shows on the watch.
    let showEpisodes = shows.flatMap { podcast in
      podcast.podcastInfo.episodes
        .compactMap { episode -> PlaybackEpisode? in
          guard let audioURL = episode.audioURL else { return nil }
          return PlaybackEpisode(
            id: "\(podcast.title)\u{1F}\(episode.title)", title: episode.title,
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
      // Show notes are most of an episode's bytes and never shown on the wrist.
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

  /// The project-wide composite key (see CLAUDE.md). `PlaybackEpisode.id` is
  /// not always that key, so dedupe and played checks go through this.
  static func key(_ episode: PlaybackEpisode) -> String {
    "\(episode.podcastTitle)\u{1F}\(episode.title)"
  }
}

#endif
