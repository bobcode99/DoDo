//
//  WatchCommand.swift
//  PodcastAnalyzer
//
//  What the watch can ask the phone to do when the user has picked the phone
//  as the play source. Deliberately tiny: Pocket Casts carries ~30 message
//  types (podcasts/WatchConstants.swift) because their watch also mutates
//  library state over the wire. Ours does not — subscriptions, progress and
//  Up Next all travel through CloudKit — so this covers transport only.
//

import Foundation

nonisolated enum WatchCommand: Codable, Sendable, Equatable {
  case togglePlayPause
  case skipForward
  case skipBackward
  case seek(to: TimeInterval)
  case setRate(Float)
  /// Hand playback over from the watch: play this episode on the phone from
  /// where the watch was, so the two never disagree about the position.
  case play(PlaybackEpisode, at: TimeInterval)

  /// "Send me the current state." The phone only pushes from its playback
  /// funnel, so a watch installed before anything played has never received a
  /// context at all. Sending this wakes the phone app, which answers with one.
  /// Pocket Casts does the same from `SessionManager.setup()` (`:18-23`).
  case requestNowPlaying

  /// Save or unsave from the watch. Saved lives in the phone's local store
  /// (`EpisodeDownloadModel.isStarred`), which CloudKit never sees.
  case setSaved(PlaybackEpisode, Bool)
  /// How many of a show's newest episodes go to the watch; 0 turns it off.
  case setWatchEpisodeCount(rssUrl: String, count: Int)
  /// Unfollow from the watch. Deleting the synced row there is not enough: the
  /// phone's backfill re-creates the row for any show it still follows.
  case unsubscribe(rssUrl: String)
}

/// What the phone decides the watch should hold. The phone owns the settings
/// and the feeds behind them, so the watch only reconciles against this.
nonisolated struct WatchLibrarySnapshot: Codable, Sendable, Equatable {
  /// The phone's Saved episodes, newest first.
  var saved: [PlaybackEpisode] = []
  /// Episodes the watch keeps downloaded, most wanted first.
  var downloads: [PlaybackEpisode] = []
  /// Feed URL to how many newest episodes go to the watch, for shows set up.
  var showEpisodeCounts: [String: Int] = [:]

  /// Choices offered on both the phone's Apple Watch screen and the watch's show menu.
  static let episodeCountChoices = [0, 1, 2, 3, 5]
}

/// What the watch reports for the phone's Apple Watch settings screen.
nonisolated struct WatchStatus: Codable, Sendable, Equatable {
  var downloadedIDs: [String] = []
}

/// Keys for the `[String: Any]` dictionaries WatchConnectivity actually moves.
/// Both sides encode their payload to JSON and post it under one key, rather
/// than spreading fields across the dictionary — it keeps the wire format in
/// step with the Codable types automatically.
nonisolated enum WatchMessageKey {
  /// A JSON-encoded `WatchCommand`, watch → phone.
  static let command = "command"
  /// A JSON-encoded `WidgetPlaybackData`, phone → watch.
  static let nowPlaying = "nowPlaying"
  /// A JSON-encoded `[PlaybackEpisode]`, phone → watch: the phone's Up Next in
  /// order (Play Next queue, then suggestions). CloudKit only carries the
  /// explicit queue, which is usually empty, so without this the watch's Up
  /// Next looked bare next to the phone's.
  static let upNext = "upNext"
  /// A JSON-encoded `WatchLibrarySnapshot`, phone → watch.
  static let library = "library"
  /// A JSON-encoded `WatchStatus`, watch → phone, in the watch's own context.
  static let watchStatus = "watchStatus"
}
