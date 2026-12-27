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

  /// `EpisodeIdentity.key`, unique within the show.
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

  init(_ info: PodcastEpisodeInfo, podcastID: UUID, key: String, feedOrder: Int) {
    self.podcastID = podcastID
    self.key = key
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

  /// Writes only what changed since `old`, so a refresh doesn't dirty the
  /// whole catalog.
  func update(from old: PodcastEpisodeInfo, to new: PodcastEpisodeInfo) {
    func set<Value: Equatable>(
      _ path: ReferenceWritableKeyPath<PodcastEpisodeModel, Value>, _ field: KeyPath<PodcastEpisodeInfo, Value>
    ) {
      if old[keyPath: field] != new[keyPath: field] { self[keyPath: path] = new[keyPath: field] }
    }
    set(\.title, \.title)
    set(\.episodeDescription, \.podcastEpisodeDescription)
    set(\.pubDate, \.pubDate)
    set(\.audioURL, \.audioURL)
    set(\.imageURL, \.imageURL)
    set(\.duration, \.duration)
    set(\.guid, \.guid)
    set(\.transcriptURL, \.transcriptURL)
    set(\.transcriptType, \.transcriptType)
    set(\.chaptersURL, \.chaptersURL)
  }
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

  func episode(guid: String) -> PodcastEpisodeInfo? {
    let podcastID = id
    return rows(FetchDescriptor(predicate: #Predicate { $0.podcastID == podcastID && $0.guid == guid })).first?.info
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
    // A view showing these episodes re-renders when `applyShowFields` sets this.
    _ = episodeCount
    do {
      return try modelContext?.fetch(descriptor) ?? []
    } catch {
      Logger.episodeRows.error("Episode fetch failed: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  typealias StoredEpisode = (row: PodcastEpisodeModel, info: PodcastEpisodeInfo)

  /// Every stored episode, for code that writes them back. Throws where the
  /// readers above return nothing: a failed read must not pass for an empty show.
  func storedEpisodes(in context: ModelContext) throws -> [StoredEpisode] {
    if !hasEpisodeRows { try moveLegacyEpisodes(in: context) }
    return try context.fetch(Self.rows(of: id)).map { ($0, $0.info) }
  }

  /// Folds a fetched feed into the show, keeping the episodes in
  /// `preservedKeys` that left it (see `PodcastInfo.merging`). When it throws,
  /// nothing was stored, so don't save the feed's cache header: the next
  /// refresh would get a 304 and never repair the show.
  @MainActor
  func mergeFeed(
    _ feed: PodcastInfo, preservedKeys: Set<String>
  ) throws -> (merged: PodcastInfo, newEpisodes: [PodcastEpisodeInfo]) {
    guard let modelContext else { throw SwiftDataError.missingModelContext }
    let stored = try storedEpisodes(in: modelContext)
    let current = stored.map(\.info)
    let identity = EpisodeIdentity(current, feed.episodes)
    let known = Set(current.map(identity.key))
    // A show that lost its rows is getting its catalog back, not new episodes.
    let isRefill = stored.isEmpty && episodeCount > 0
    let newEpisodes = isRefill ? [] : feed.episodes.filter { !known.contains(identity.key($0)) }

    let merged = podcastInfo(with: current).merging(updatedFrom: feed, preservedKeys: preservedKeys)
    // Before the write: it throws, and until then nothing has changed.
    try moveRecords(from: stored, to: merged, in: modelContext)
    write(merged, over: stored, in: modelContext)
    return (merged, newEpisodes)
  }

  /// Makes the show and its rows match `info`.
  func write(_ info: PodcastInfo, over stored: [StoredEpisode], in context: ModelContext) {
    let identity = EpisodeIdentity(stored.map(\.info), info.episodes)
    var stale: [String: StoredEpisode] = [:]
    for episode in stored {
      if let twin = stale.updateValue(episode, forKey: identity.key(episode.info)) { context.delete(twin.row) }
    }
    var seen: Set<String> = []
    let incoming = info.episodes.map { (key: identity.key($0), episode: $0) }.filter { seen.insert($0.key).inserted }

    // Oldest first, keeping each row's number while it still climbs. New
    // episodes at the old end count down from the row above them.
    let newAtOldEnd = incoming.reversed().prefix { stale[$0.key] == nil }.count
    let oldestKept = incoming.reversed().lazy.compactMap { stale[$0.key]?.row.feedOrder }.first
    var order = (oldestKept ?? newAtOldEnd) - newAtOldEnd - 1

    for (key, episode) in incoming.reversed() {
      if let (row, old) = stale.removeValue(forKey: key) {
        if row.feedOrder <= order { row.feedOrder = order + 1 }
        order = row.feedOrder
        if row.key != key { row.key = key }
        row.update(from: old, to: episode)
      } else {
        order += 1
        context.insert(PodcastEpisodeModel(episode, podcastID: id, key: key, feedOrder: order))
      }
    }
    for (row, _) in stale.values { context.delete(row) }

    applyShowFields(info)
    episodeCount = incoming.count
  }

  /// Moves the episodes out of `legacyPodcastInfo`.
  func moveLegacyEpisodes(in context: ModelContext) throws {
    let legacy = legacyPodcastInfo
    if legacy.rssUrl.isEmpty, !rssUrl.isEmpty {
      // The old column didn't load, so leave it and the show's fields alone.
      // Without the header the next refresh downloads the whole feed again.
      httpCacheHeader = nil
    } else {
      write(legacy, over: try context.fetch(Self.rows(of: id)).map { ($0, $0.info) }, in: context)
      legacyPodcastInfo = PodcastInfo()
    }
    hasEpisodeRows = true
  }
}

// MARK: - Adding, finding, deleting and migrating

extension ModelContext {
  /// Adds a show together with its episode rows.
  @discardableResult
  func insertPodcast(_ info: PodcastInfo, lastUpdated: Date = .now, isSubscribed: Bool = true) -> PodcastInfoModel {
    let podcast = PodcastInfoModel(podcastInfo: info, lastUpdated: lastUpdated, isSubscribed: isSubscribed)
    insert(podcast)
    podcast.write(info, over: [], in: self)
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
/// device. Runs before anything else reads the library.
///
/// Not a `SchemaMigrationPlan`: released stores carry several unversioned
/// shapes, and a plan rejects any it doesn't list, which would reset the
/// library. SwiftData adds the table and columns by itself from every shape;
/// this moves the data one show per save, so a launch killed halfway loses
/// nothing and the next one continues. A show that can't be moved reads as
/// empty until its next refresh or the next launch, which try again first.
@MainActor
enum EpisodeRowMigration {
  static func run(in context: ModelContext) {
    let pending: [PodcastInfoModel]
    do {
      pending = try context.fetch(FetchDescriptor(predicate: #Predicate { !$0.hasEpisodeRows }))
    } catch {
      Logger.episodeRows.error("Episode migration couldn't start: \(error.localizedDescription, privacy: .public)")
      return
    }
    guard !pending.isEmpty else { return }
    var moved = 0
    for podcast in pending {
      do {
        try podcast.moveLegacyEpisodes(in: context)
        try context.save()
        moved += 1
      } catch {
        context.rollback()
        Logger.episodeRows.error("Episode migration failed for a show: \(error.localizedDescription, privacy: .public)")
      }
    }
    Logger.episodeRows.info("Moved \(moved) of \(pending.count) shows to episode rows")
  }
}

extension Logger {
  nonisolated static let episodeRows = Logger(subsystem: "com.podcast.analyzer", category: "EpisodeRows")
}
