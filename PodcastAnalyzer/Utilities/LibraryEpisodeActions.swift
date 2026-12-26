//
//  LibraryEpisodeActions.swift
//  PodcastAnalyzer
//
//  Every star and played change made in the app, plus the batch fetch, download
//  and delete the Library sub-views share.
//

import Foundation
import SwiftData

@MainActor
enum LibraryEpisodeActions {
  /// Fetch all EpisodeDownloadModels keyed by ID for batch lookups.
  static func batchFetchEpisodeModels(from context: ModelContext) -> [String: EpisodeDownloadModel] {
    let descriptor = FetchDescriptor<EpisodeDownloadModel>()
    guard let results = try? context.fetch(descriptor) else { return [:] }
    var models: [String: EpisodeDownloadModel] = [:]
    for model in results { models[model.id] = model }
    return models
  }

  /// The stored row for an episode, inserted when there is none yet.
  static func storedModel(
    title: String,
    podcastTitle: String,
    audioURL: String?,
    imageURL: String?,
    pubDate: Date?,
    in context: ModelContext
  ) -> EpisodeDownloadModel {
    let key = EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: title)
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(predicate: #Predicate { $0.id == key })
    if let model = try? context.fetch(descriptor).first { return model }
    let model = EpisodeDownloadModel(
      episodeTitle: title,
      podcastTitle: podcastTitle,
      audioURL: audioURL ?? "",
      imageURL: imageURL,
      pubDate: pubDate
    )
    context.insert(model)
    return model
  }

  static func storedModel(for episode: LibraryEpisode, in context: ModelContext) -> EpisodeDownloadModel {
    storedModel(
      title: episode.episodeInfo.title,
      podcastTitle: episode.podcastTitle,
      audioURL: episode.episodeInfo.audioURL,
      imageURL: episode.imageURL,
      pubDate: episode.episodeInfo.pubDate,
      in: context
    )
  }

  static func setStarred(_ starred: Bool, on model: EpisodeDownloadModel) {
    model.isStarred = starred
    model.modelContext?.saveOrLog()
    NotificationCenter.default.post(name: .episodeStarChanged, object: nil)
  }

  static func setPlayed(_ played: Bool, on model: EpisodeDownloadModel) {
    // Pause before marking: pausing writes the live position, and after the
    // mark that write reads as a replay and undoes it.
    if played {
      AudioManager.shared.pauseIfCurrent(episodeId: model.id)
    }
    // Either way the episode starts over. Before the mark, which sends the
    // position to other devices.
    model.lastPlaybackPosition = 0
    model.setCompleted(played)
    model.modelContext?.saveOrLog()
  }

  /// Toggle the star/saved state of an episode.
  /// When `createIfMissing` is true, creates an EpisodeDownloadModel if none exists (used by LatestEpisodesView).
  static func toggleStar(
    _ episode: LibraryEpisode,
    episodeModels: inout [String: EpisodeDownloadModel],
    context: ModelContext,
    createIfMissing: Bool = false
  ) {
    if episodeModels[episode.id] == nil, createIfMissing {
      episodeModels[episode.id] = storedModel(for: episode, in: context)
    }
    guard let model = episodeModels[episode.id] else { return }
    setStarred(!model.isStarred, on: model)
  }

  /// Toggle the played/completed state of an episode.
  /// When `createIfMissing` is true, creates an EpisodeDownloadModel if none exists (used by LatestEpisodesView).
  static func togglePlayed(
    _ episode: LibraryEpisode,
    episodeModels: inout [String: EpisodeDownloadModel],
    context: ModelContext,
    createIfMissing: Bool = false
  ) {
    if episodeModels[episode.id] == nil, createIfMissing {
      episodeModels[episode.id] = storedModel(for: episode, in: context)
    }
    guard let model = episodeModels[episode.id] else { return }
    setPlayed(!model.isCompleted, on: model)
  }

  /// Start downloading an episode.
  static func downloadEpisode(_ episode: LibraryEpisode) {
    DownloadManager.shared.downloadEpisode(
      episode: episode.episodeInfo,
      podcastTitle: episode.podcastTitle,
      language: episode.language
    )
  }

  /// Delete a downloaded episode's local audio file.
  static func deleteDownload(
    _ episode: LibraryEpisode,
    episodeModels _: [String: EpisodeDownloadModel],
    context _: ModelContext
  ) {
    DownloadManager.shared.deleteDownload(
      episodeTitle: episode.episodeInfo.title,
      podcastTitle: episode.podcastTitle
    )
  }
}
