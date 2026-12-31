//
//  WatchCommand.swift
//  PodcastAnalyzer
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

  case setSaved(PlaybackEpisode, Bool)
  case setWatchEpisodeCount(rssUrl: String, count: Int)
  case unsubscribe(rssUrl: String)

  /// "What is being said around here?" Answered with a `WatchTranscript`.
  /// The time is the watch's own, nil when the phone is the one playing.
  case transcript(podcastTitle: String, episodeTitle: String, at: TimeInterval?)
}

/// A few minutes of an episode's words. The phone's clock comes along, so the
/// watch can follow the phone's player between answers.
nonisolated struct WatchTranscript: Codable, Sendable, Equatable {
  struct Line: Codable, Sendable, Equatable, Identifiable {
    var start: TimeInterval
    var text: String
    var id: TimeInterval { start }
  }

  /// Why there may be no lines.
  enum State: String, Codable, Sendable {
    case ready, gettingLanguage, failed, notAllowed, noTranscript
  }

  var state = State.ready
  var lines: [Line] = []
  var phoneTime: TimeInterval = 0
  /// 0 while the phone is paused.
  var phoneRate: Double = 0

  /// The line being said at `time`: the last one that has begun.
  func line(at time: TimeInterval) -> Line? { lines.last { $0.start <= time } }
}

nonisolated struct WatchLibrarySnapshot: Codable, Sendable, Equatable {
  var saved: [PlaybackEpisode] = []
  var downloads: [PlaybackEpisode] = []
  var showEpisodeCounts: [String: Int] = [:]

  static let episodeCountChoices = [0, 1, 2, 3, 5]
}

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
  /// A JSON-encoded `WatchTranscript`, phone → watch, in a reply.
  static let transcript = "transcript"
}
