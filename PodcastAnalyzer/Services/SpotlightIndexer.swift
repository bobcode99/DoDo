//
//  SpotlightIndexer.swift
//  PodcastAnalyzer
//
//  Puts followed shows and starred episodes in Spotlight, as the same app
//  entities Siri and Shortcuts use, so a search result opens or plays them.
//

import AppIntents
import CoreSpotlight
import OSLog
import SwiftData

extension PodcastAppEntity: IndexedEntity {}
extension PodcastEpisodeEntity: IndexedEntity {}

@MainActor
enum SpotlightIndexer {
  /// Replaces the whole index. Cheap at a library's size, and a show that was
  /// unfollowed or an episode that was unstarred can't linger in results.
  static func reindexAll() async {
    let index = CSSearchableIndex.default()
    do {
      try await index.deleteAppEntities(ofType: PodcastAppEntity.self)
      try await index.deleteAppEntities(ofType: PodcastEpisodeEntity.self)
      try await index.indexAppEntities(AppIntentsModelStore.subscribedPodcasts())
      try await index.indexAppEntities(PodcastEpisodeEntity.entities(starredEpisodes()))
    } catch {
      logger.error("Spotlight reindex failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  static func starredEpisodes() -> [PlaybackEpisode] {
    guard let context = AppIntentsModelStore.container?.mainContext else { return [] }
    let models = (try? context.fetch(FetchDescriptor<EpisodeDownloadModel>(predicate: #Predicate { $0.isStarred }))) ?? []
    return models.map { model in
      PlaybackEpisode(
        id: model.id, title: model.episodeTitle, podcastTitle: model.podcastTitle,
        audioURL: model.audioURL, imageURL: model.imageURL, episodeDescription: nil,
        pubDate: model.pubDate, duration: model.duration > 0 ? Int(model.duration) : nil, guid: nil)
    }
  }

  private static let logger = Logger(subsystem: "com.podcast.analyzer", category: "Spotlight")
}

/// The system asks for a reindex after restoring a backup or rebuilding its
/// index; both answers are the same full replace.
extension PodcastEntityQuery: IndexedEntityQuery {
  func reindexEntities(for identifiers: [String], indexDescription: CSSearchableIndexDescription) async throws {
    await SpotlightIndexer.reindexAll()
  }

  func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
    await SpotlightIndexer.reindexAll()
  }
}

extension PodcastEpisodeEntity.PodcastEpisodeEntityQuery: IndexedEntityQuery {
  func reindexEntities(for identifiers: [String], indexDescription: CSSearchableIndexDescription) async throws {
    await SpotlightIndexer.reindexAll()
  }

  func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
    await SpotlightIndexer.reindexAll()
  }
}
