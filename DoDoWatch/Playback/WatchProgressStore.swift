//
//  WatchProgressStore.swift
//  DoDoWatch
//
//  Reads and writes PlaybackProgressModel — the CloudKit-mirrored row the
//  phone and Mac also write. This is the whole of watch↔phone progress sync:
//  no comparator, no message passing. Pocket Casts needs both because their
//  truth lives on their own server; ours lives in the user's private database,
//  which Apple already replicates to the watch.
//

import Foundation
import SwiftData

@MainActor
final class WatchProgressStore {
  static let shared = WatchProgressStore()

  private var context: ModelContext?

  private init() {}

  func setModelContainer(_ container: ModelContainer) {
    context = container.mainContext
  }

  /// Saved position for an episode, or 0 if this Apple ID has never played it.
  func position(for id: String) -> TimeInterval {
    guard let context else { return 0 }
    let descriptor = FetchDescriptor<PlaybackProgressModel>(
      predicate: #Predicate { $0.id == id }
    )
    guard let row = try? context.fetch(descriptor).first else { return 0 }
    // A finished episode restarts rather than resuming one second from the end.
    return row.isCompleted ? 0 : row.lastPlaybackPosition
  }

  /// Where to start `episode`: this record, or the iPhone's live position
  /// when that is newer. iCloud can trail the phone by minutes, so pausing
  /// there and pressing Play here started behind.
  func resumePosition(for episode: WatchPlayableEpisode) -> TimeInterval {
    let row = row(for: episode.progressKey)
    return Self.resumePosition(
      saved: row.map { $0.isCompleted ? 0 : $0.lastPlaybackPosition } ?? 0,
      savedAt: row?.updatedAt, live: WatchSessionManager.shared.nowPlaying, episode: episode)
  }

  static func resumePosition(
    saved: TimeInterval, savedAt: Date?, live: WidgetPlaybackData?,
    episode: WatchPlayableEpisode, now: Date = .now
  ) -> TimeInterval {
    guard let live, live.podcastTitle == episode.podcastTitle, live.episodeTitle == episode.title,
      live.positionDate ?? live.lastUpdated > savedAt ?? .distantPast
    else { return saved }
    // Still playing there, so it has moved on since it was sent.
    let position = live.currentTime + (live.isPlaying ? now.timeIntervalSince(live.lastUpdated) : 0)
    // Finished there: restart, as `position(for:)` does for a completed row.
    return live.duration > 0 && position >= live.duration - 30 ? 0 : position
  }

  func isCompleted(_ id: String) -> Bool {
    row(for: id)?.isCompleted ?? false
  }

  func setCompleted(id: String, _ completed: Bool) {
    guard let context else { return }
    let row = row(for: id) ?? {
      let row = PlaybackProgressModel(id: id)
      context.insert(row)
      return row
    }()
    row.isCompleted = completed
    row.lastPlaybackPosition = 0
    if completed { row.lastPlayedDate = Date.now }
    row.updatedAt = Date.now
    row.deviceName = Self.deviceName
    try? context.save()
  }

  private func row(for id: String) -> PlaybackProgressModel? {
    try? context?.fetch(FetchDescriptor<PlaybackProgressModel>(predicate: #Predicate { $0.id == id })).first
  }

  func record(id: String, position: TimeInterval, duration: TimeInterval) {
    guard let context else { return }

    let descriptor = FetchDescriptor<PlaybackProgressModel>(
      predicate: #Predicate { $0.id == id }
    )
    let row = try? context.fetch(descriptor).first

    // Treat the last 30s as finished, matching how the phone marks completion
    // rather than requiring the user to sit through trailing credits.
    let isCompleted = duration > 0 && position >= duration - 30

    if let row {
      row.lastPlaybackPosition = position
      if duration > 0 { row.duration = duration }
      row.isCompleted = isCompleted
      if isCompleted { row.lastPlayedDate = Date.now }
      row.updatedAt = Date.now
      row.deviceName = Self.deviceName
    } else {
      context.insert(
        PlaybackProgressModel(
          id: id,
          lastPlaybackPosition: position,
          duration: duration,
          isCompleted: isCompleted,
          lastPlayedDate: isCompleted ? Date.now : nil,
          updatedAt: Date.now,
          deviceName: Self.deviceName
        )
      )
    }
    try? context.save()
  }

  /// Diagnostic only — the phone never merges on this, only on `updatedAt`.
  private static let deviceName = "Apple Watch"
}
