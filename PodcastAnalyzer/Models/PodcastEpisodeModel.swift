//
//  PodcastEpisodeModel.swift
//  PodcastAnalyzer
//
//  One row per episode of a stored show, so the store can filter, sort and
//  count episodes without decoding a show's whole back catalog.
//

import Foundation
import OSLog
import SwiftData

@Model
final class PodcastEpisodeModel {
  // Unique because the background sync and the main context can both save the
  // same new episode; the second save updates the row instead of adding one.
  #Unique<PodcastEpisodeModel>([\.podcastID, \.key])
  #Index<PodcastEpisodeModel>([\.podcastID, \.feedOrder], [\.podcastID, \.title], [\.audioURL])

  /// `PodcastInfoModel.id`. Not a `@Relationship`: setting one loads every
  /// episode of the show, which made adding a single episode cost 100 ms.
  /// Delete a show through `ModelContext.deletePodcast(_:)` so its rows go too.
  var podcastID = UUID()

  /// `PodcastEpisodeInfo.feedKey`.
  var key: String = ""

  /// Position in the feed, highest first. Counting from the oldest end lets a
  /// new episode go on top without renumbering the rest.
  var feedOrder: Int = 0

  var title: String = ""
  var episodeDescription: String?
  var pubDate: Date?
  var audioURL: String?
  var imageURL: String?
  var duration: Int?
  var guid: String?
  var transcriptURL: String?
  var transcriptType: String?
  var chaptersURL: String?

  init(_ info: PodcastEpisodeInfo, podcastID: UUID, feedOrder: Int) {
    self.podcastID = podcastID
    self.key = info.feedKey
    self.feedOrder = feedOrder
    self.title = info.title
    self.episodeDescription = info.podcastEpisodeDescription
    self.pubDate = info.pubDate
    self.audioURL = info.audioURL
    self.imageURL = info.imageURL
    self.duration = info.duration
    self.guid = info.guid
    self.transcriptURL = info.transcriptURL
    self.transcriptType = info.transcriptType
    self.chaptersURL = info.chaptersURL
  }

  var info: PodcastEpisodeInfo {
    PodcastEpisodeInfo(
      title: title,
      podcastEpisodeDescription: episodeDescription,
      pubDate: pubDate,
      audioURL: audioURL,
      imageURL: imageURL,
      duration: duration,
      guid: guid,
      transcriptURL: transcriptURL,
      transcriptType: transcriptType,
      chaptersURL: chaptersURL
    )
  }

  /// Writes only what changed, so a refresh doesn't dirty the whole catalog.
  func update(from info: PodcastEpisodeInfo) {
    func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<PodcastEpisodeModel, Value>, _ value: Value) {
      if self[keyPath: path] != value { self[keyPath: path] = value }
    }
    set(\.title, info.title)
    set(\.episodeDescription, info.podcastEpisodeDescription)
    set(\.pubDate, info.pubDate)
    set(\.audioURL, info.audioURL)
    set(\.imageURL, info.imageURL)
    set(\.duration, info.duration)
    set(\.guid, info.guid)
    set(\.transcriptURL, info.transcriptURL)
    set(\.transcriptType, info.transcriptType)
    set(\.chaptersURL, info.chaptersURL)
  }
}

extension PodcastEpisodeInfo {
  /// What makes two feed entries the same episode: GUID, else audio URL, else title.
  nonisolated var feedKey: String { guid ?? audioURL ?? title }
}

// MARK: - Episodes of a show

extension PodcastInfoModel {
  /// The show with every episode, in feed order. Loads the whole catalog: use
  /// the show's own columns, `latestEpisodes(_:)` or `episode(titled:)` when
  /// that is all you need.
  var podcastInfo: PodcastInfo {
    podcastInfo(with: episodes(Self.rows(of: id)))
  }

  /// The show's own fields with `episodes` in place of its catalog.
  func podcastInfo(with episodes: [PodcastEpisodeInfo]) -> PodcastInfo {
    PodcastInfo(
      title: title,
      description: feedDescription,
      episodes: episodes,
      rssUrl: rssUrl,
      imageURL: imageURL,
      language: feedLanguage,
      author: feedAuthor.isEmpty ? nil : feedAuthor,
      category: feedCategory,
      peopleJSON: feedPeopleJSON
    )
  }

  /// The first `count` episodes in feed order.
  func latestEpisodes(_ count: Int) -> [PodcastEpisodeInfo] {
    var descriptor = Self.rows(of: id)
    descriptor.fetchLimit = count
    return episodes(descriptor)
  }

  func episode(titled title: String) -> PodcastEpisodeInfo? {
    let podcastID = id
    // Newest of any that share the title. Sorted in memory: a store sort makes
    // SQLite walk the show by feed order instead of using the title index.
    return rows(FetchDescriptor(predicate: #Predicate { $0.podcastID == podcastID && $0.title == title }))
      .max { $0.feedOrder < $1.feedOrder }?.info
  }

  /// The episodes with these titles, in feed order.
  func episodes(titled titles: Set<String>) -> [PodcastEpisodeInfo] {
    let podcastID = id
    let titles = Array(titles)
    return episodes(FetchDescriptor(
      predicate: #Predicate { $0.podcastID == podcastID && titles.contains($0.title) },
      sortBy: [SortDescriptor(\.feedOrder, order: .reverse)]
    ))
  }

  /// The episodes whose title or description contains `query`, in feed order.
  func episodes(matching query: String) -> [PodcastEpisodeInfo] {
    let podcastID = id
    return episodes(FetchDescriptor(
      predicate: #Predicate {
        $0.podcastID == podcastID
          && ($0.title.localizedStandardContains(query)
            || ($0.episodeDescription?.localizedStandardContains(query) ?? false))
      },
      sortBy: [SortDescriptor(\.feedOrder, order: .reverse)]
    ))
  }

  // Sorted even where order doesn't matter: unsorted, a whole-show fetch skips
  // the feed order index and takes four times as long.
  private static func rows(of podcastID: UUID) -> FetchDescriptor<PodcastEpisodeModel> {
    FetchDescriptor(
      predicate: #Predicate { $0.podcastID == podcastID },
      sortBy: [SortDescriptor(\.feedOrder, order: .reverse)]
    )
  }

  private func episodes(_ descriptor: FetchDescriptor<PodcastEpisodeModel>) -> [PodcastEpisodeInfo] {
    rows(descriptor).map(\.info)
  }

  private func rows(_ descriptor: FetchDescriptor<PodcastEpisodeModel>) -> [PodcastEpisodeModel] {
    // A view showing these episodes re-renders when `applyPodcastInfo` sets this.
    _ = episodeCount
    do {
      return try modelContext?.fetch(descriptor) ?? []
    } catch {
      Logger.episodeRows.error("Episode fetch failed: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  func writeEpisodeRows(_ episodes: [PodcastEpisodeInfo]) {
    guard let modelContext else { return }
    do {
      try writeEpisodeRows(episodes, in: modelContext)
    } catch {
      Logger.episodeRows.error("Episode write failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Makes the show's rows match `episodes`. Throws before changing anything.
  func writeEpisodeRows(_ episodes: [PodcastEpisodeInfo], in context: ModelContext) throws {
    var stale = Dictionary(
      try context.fetch(Self.rows(of: id)).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    var seen: Set<String> = []
    let incoming = episodes.filter { seen.insert($0.feedKey).inserted }

    // Oldest first, keeping each row's number while it still climbs. New
    // episodes at the old end count down from the row above them.
    let newAtOldEnd = incoming.reversed().prefix { stale[$0.feedKey] == nil }.count
    let oldestKept = incoming.reversed().lazy.compactMap { stale[$0.feedKey]?.feedOrder }.first
    var order = (oldestKept ?? newAtOldEnd) - newAtOldEnd - 1

    for episode in incoming.reversed() {
      if let row = stale.removeValue(forKey: episode.feedKey) {
        if row.feedOrder <= order { row.feedOrder = order + 1 }
        order = row.feedOrder
        row.update(from: episode)
      } else {
        order += 1
        context.insert(PodcastEpisodeModel(episode, podcastID: id, feedOrder: order))
      }
    }
    for row in stale.values { context.delete(row) }
  }
}

// MARK: - Adding, finding, deleting and migrating

extension ModelContext {
  /// Adds a show together with its episode rows.
  @discardableResult
  func insertPodcast(_ info: PodcastInfo, lastUpdated: Date = .now, isSubscribed: Bool = true) -> PodcastInfoModel {
    let podcast = PodcastInfoModel(podcastInfo: info, lastUpdated: lastUpdated, isSubscribed: isSubscribed)
    insert(podcast)
    podcast.writeEpisodeRows(info.episodes)
    return podcast
  }

  /// The stored episode that plays `audioURL`, with its show.
  func podcastEpisode(audioURL: String) throws -> (podcast: PodcastInfoModel, episode: PodcastEpisodeInfo)? {
    for row in try fetch(FetchDescriptor<PodcastEpisodeModel>(predicate: #Predicate { $0.audioURL == audioURL })) {
      let podcastID = row.podcastID
      if let podcast = try fetch(FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.id == podcastID })).first {
        return (podcast, row.info)
      }
    }
    return nil
  }

  /// Deletes a show together with its episode rows.
  func deletePodcast(_ podcast: PodcastInfoModel) {
    let podcastID = podcast.id
    do {
      for row in try fetch(FetchDescriptor<PodcastEpisodeModel>(predicate: #Predicate { $0.podcastID == podcastID })) {
        delete(row)
      }
    } catch {
      Logger.episodeRows.error("Episode delete failed: \(error.localizedDescription, privacy: .public)")
    }
    delete(podcast)
  }
}

/// Moves each show's episodes out of `legacyPodcastInfo` into rows, once per
/// device. Runs before anything else reads the library, so no other code has
/// to handle a show that hasn't moved.
///
/// Not a `SchemaMigrationPlan`: released stores carry several unversioned
/// shapes, and a plan rejects any it doesn't list, which would reset the
/// library. SwiftData adds the table and columns by itself from every shape;
/// this moves the data one show per save, so a launch killed halfway loses
/// nothing and the next one continues.
@MainActor
enum EpisodeRowMigration {
  static func run(in context: ModelContext) {
    do {
      let pending = try context.fetch(FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { !$0.hasEpisodeRows }))
      for podcast in pending {
        let legacy = podcast.legacyPodcastInfo
        // Never blank out a show from an old column that didn't load.
        guard !legacy.rssUrl.isEmpty || podcast.rssUrl.isEmpty else { continue }
        try podcast.writeEpisodeRows(legacy.episodes, in: context)
        podcast.applyShowFields(legacy)
        podcast.legacyPodcastInfo = PodcastInfo()
        podcast.hasEpisodeRows = true
        try context.save()
      }
      if !pending.isEmpty { Logger.episodeRows.info("Moved \(pending.count) shows to episode rows") }
    } catch {
      context.rollback()
      Logger.episodeRows.error("Episode migration stopped: \(error.localizedDescription, privacy: .public)")
    }
  }
}

extension Logger {
  nonisolated fileprivate static let episodeRows = Logger(subsystem: "com.podcast.analyzer", category: "EpisodeRows")
}
