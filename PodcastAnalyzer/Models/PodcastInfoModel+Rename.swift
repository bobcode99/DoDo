//
//  PodcastInfoModel+Rename.swift
//  PodcastAnalyzer
//
//  Playback state, queue entries, analyses and transcripts are keyed by the
//  show's and episode's titles, so a publisher's retitle has to move them.
//

import Foundation
import SwiftData

extension PodcastInfoModel {
  /// Moves what is keyed by this show's old titles to the titles in `incoming`.
  /// Call before `write`, and save both together.
  ///
  /// The iCloud records live in a different store from the feed, so that one
  /// save is not atomic across the two. Nothing is deleted here except a record
  /// that has first been folded into another, and a failed save leaves the old
  /// feed header in place, so the next refresh runs this again.
  @MainActor
  func moveRecords(from stored: [StoredEpisode], to incoming: PodcastInfo, in context: ModelContext) throws {
    let oldShow = title
    let newShow = incoming.title
    let identity = EpisodeIdentity(stored.map(\.info), incoming.episodes)
    let oldTitles = Dictionary(
      stored.map { (identity.key($0.info), $0.info.title) }, uniquingKeysWith: { first, _ in first })
    var renamed: [String: String] = [:]
    var unchanged: Set<String> = []
    for episode in incoming.episodes {
      guard let old = oldTitles[identity.key(episode)] else { continue }
      if old == episode.title {
        unchanged.insert(old)
      } else if renamed[old] == nil {
        renamed[old] = episode.title
      }
    }
    // Another episode still answers to this title, so its records stay.
    for old in unchanged { renamed[old] = nil }
    guard oldShow != newShow || !renamed.isEmpty else { return }

    // Two stored shows can share a name; then only this show's episodes move.
    let nameIsShared = try context.fetchCount(
      FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.title == oldShow })) > 1
    let own = Set(stored.map(\.info.title))
    func newTitle(for episodeTitle: String) -> String? {
      if nameIsShared && !own.contains(episodeTitle) { return nil }
      let title = renamed[episodeTitle] ?? episodeTitle
      return oldShow != newShow || title != episodeTitle ? title : nil
    }
    func key(_ show: String, _ episode: String) -> String {
      EpisodeKeyUtils.makeKey(podcastTitle: show, episodeTitle: episode)
    }

    // Fetch everything before changing anything, so a failed read changes nothing.
    let downloads = try context.fetch(
      FetchDescriptor<EpisodeDownloadModel>(predicate: #Predicate { $0.podcastTitle == oldShow }))
    let queued = try context.fetch(
      FetchDescriptor<QueueItemModel>(predicate: #Predicate { $0.podcastTitle == oldShow }))
    let analyses = try context.fetch(
      FetchDescriptor<EpisodeAIAnalysis>(predicate: #Predicate { $0.podcastTitle == oldShow }))

    // Progress and transcripts carry only the combined key.
    var newKeys: [String: String] = [:]
    for episodeTitle in own.union(downloads.map(\.episodeTitle)) {
      if let title = newTitle(for: episodeTitle) { newKeys[key(oldShow, episodeTitle)] = key(newShow, title) }
    }
    let oldKeys = Array(newKeys.keys)
    let targetKeys = Array(newKeys.values)
    let progress = try context.fetch(
      FetchDescriptor<PlaybackProgressModel>(predicate: #Predicate { oldKeys.contains($0.id) }))
    let transcripts = try context.fetch(
      FetchDescriptor<EpisodeTranscriptModel>(predicate: #Predicate { oldKeys.contains($0.episodeId) }))
    // Another device's progress may already have made a record under a new key.
    let occupants = try context.fetch(
      FetchDescriptor<EpisodeDownloadModel>(predicate: #Predicate { targetKeys.contains($0.id) }))
      .filter { newKeys[$0.id] == nil }
    var occupant = Dictionary(occupants.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    for model in downloads {
      guard let title = newTitle(for: model.episodeTitle) else { continue }
      let id = key(newShow, title)
      if let twin = occupant.removeValue(forKey: id) {
        model.fold(twin)
        context.delete(twin)
      }
      model.id = id
      model.episodeTitle = title
      model.podcastTitle = newShow
      model.followRename()
    }
    for item in queued {
      guard let title = newTitle(for: item.episodeTitle) else { continue }
      item.id = key(newShow, title)
      item.episodeTitle = title
      item.podcastTitle = newShow
    }
    for analysis in analyses {
      guard let title = newTitle(for: analysis.episodeTitle) else { continue }
      analysis.episodeTitle = title
      analysis.podcastTitle = newShow
    }
    for row in progress { row.id = newKeys[row.id] ?? row.id }
    for row in transcripts { row.episodeId = newKeys[row.episodeId] ?? row.episodeId }

    // The player holds the old keys in memory and would write them back.
    AudioManager.shared.rename { episode in
      guard episode.podcastTitle == oldShow, let title = newTitle(for: episode.title) else { return nil }
      return (newShow, title)
    }
    if oldShow != newShow && !nameIsShared { Self.moveFormatHint(from: oldShow, to: newShow) }
  }

  @MainActor
  private static func moveFormatHint(from oldShow: String, to newShow: String) {
    let hint = AISettingsManager.shared.formatHint(for: oldShow)
    if !hint.isEmpty { AISettingsManager.shared.saveFormatHint(hint, for: newShow) }
  }
}

private extension EpisodeDownloadModel {
  /// Takes over what `other`, a second record of the same episode, knows.
  func fold(_ other: EpisodeDownloadModel) {
    if (other.progressUpdatedAt ?? .distantPast) > (progressUpdatedAt ?? .distantPast) {
      lastPlaybackPosition = other.lastPlaybackPosition
      isCompleted = other.isCompleted
      progressUpdatedAt = other.progressUpdatedAt
    }
    lastPlayedDate = [lastPlayedDate, other.lastPlayedDate].compactMap(\.self).max()
    playCount = max(playCount, other.playCount)
    duration = max(duration, other.duration)
    isStarred = isStarred || other.isStarred
    notes = notes ?? other.notes
    if localAudioPath == nil {
      localAudioPath = other.localAudioPath
      downloadedDate = other.downloadedDate
      fileSize = other.fileSize
    }
  }

  /// The audio file is looked up by title too, so it is renamed with the record.
  /// Safe to repeat: a file already moved is only pointed at.
  func followRename() {
    guard let path = localAudioPath, !path.isEmpty else { return }
    let old = URL(filePath: path)
    let new = old.deletingLastPathComponent().appending(
      path: FileStorageManager.audioBaseName(podcast: podcastTitle, episode: episodeTitle)
        + "." + old.pathExtension)
    let files = FileManager.default
    if files.fileExists(atPath: new.path) {
      // Both there means `new` belongs to another episode.
      if !files.fileExists(atPath: path) { localAudioPath = new.path }
    } else if (try? files.moveItem(at: old, to: new)) != nil {
      localAudioPath = new.path
    }
  }
}

extension AudioManager {
  /// Re-keys the current and queued episodes for which `titles` returns new names.
  func rename(_ titles: (PlaybackEpisode) -> (show: String, episode: String)?) {
    func renamed(_ episode: PlaybackEpisode) -> PlaybackEpisode {
      guard let new = titles(episode) else { return episode }
      return PlaybackEpisode(
        id: EpisodeKeyUtils.makeKey(podcastTitle: new.show, episodeTitle: new.episode),
        title: new.episode, podcastTitle: new.show, audioURL: episode.audioURL,
        imageURL: episode.imageURL, episodeDescription: episode.episodeDescription,
        pubDate: episode.pubDate, duration: episode.duration, guid: episode.guid)
    }
    if let current = currentEpisode, titles(current) != nil { currentEpisode = renamed(current) }
    if queuedEpisodes.contains(where: { titles($0) != nil }) {
      queue = queue.map { item in item.episode.map { .episode(renamed($0)) } ?? item }
    }
  }
}
