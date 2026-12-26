//
//  WatchComplicationState.swift
//  DoDoWatch / DoDoWatchWidget
//
//  What the watch face shows. Kept to four primitives in App Group
//  UserDefaults rather than reusing `WidgetPlaybackData`: the widget extension
//  is a separate process, and sharing that type would mean compiling all of
//  SharedCore — SwiftData models, FeedKit — into a target that renders one
//  line of text.
//
//  App Groups do work here, unlike phone↔watch: both processes are on the
//  same device.
//

import Foundation

struct WatchComplicationState: Equatable, Sendable {
  var episodeTitle: String
  var podcastTitle: String
  var progress: Double
  var isPlaying: Bool
  /// When the episode started and will end on the wall clock while playing, so
  /// the face advances the ring without reloads. Nil while paused.
  var playingSpan: ClosedRange<Date>?

  static let empty = WatchComplicationState(
    episodeTitle: "", podcastTitle: "", progress: 0, isPlaying: false)

  var hasEpisode: Bool { !episodeTitle.isEmpty }

  static func span(
    position: TimeInterval, duration: TimeInterval, rate: Double = 1, at date: Date
  ) -> ClosedRange<Date>? {
    guard duration > 0, rate > 0 else { return nil }
    let start = date.addingTimeInterval(-min(max(position, 0), duration) / rate)
    return start...start.addingTimeInterval(duration / rate)
  }

  /// Reloads are scarce on watchOS, so a playing episode asks for one only
  /// after a jump: an end that moved by more than two minutes.
  func needsReload(replacing old: Self) -> Bool {
    if episodeTitle != old.episodeTitle || isPlaying != old.isPlaying { return true }
    guard let playingSpan, let oldSpan = old.playingSpan else {
      return playingSpan != old.playingSpan || abs(progress - old.progress) > 0.01
    }
    return abs(playingSpan.upperBound.timeIntervalSince(oldSpan.upperBound)) > 120
  }
}

enum WatchComplicationStore {
  static let appGroupIdentifier = "group.com.jn.PodcastAnalyzer"

  /// Widget kind, shared so the app can reload exactly this timeline.
  static let widgetKind = "DoDoNowPlayingComplication"

  private enum Key {
    static let episodeTitle = "watch.nowPlaying.episodeTitle"
    static let podcastTitle = "watch.nowPlaying.podcastTitle"
    static let progress = "watch.nowPlaying.progress"
    static let isPlaying = "watch.nowPlaying.isPlaying"
    static let playingStart = "watch.nowPlaying.playingStart"
    static let playingEnd = "watch.nowPlaying.playingEnd"
  }

  private static var defaults: UserDefaults? {
    UserDefaults(suiteName: appGroupIdentifier)
  }

  static func read() -> WatchComplicationState {
    guard let defaults else { return .empty }
    var span: ClosedRange<Date>?
    if let start = defaults.object(forKey: Key.playingStart) as? Date,
      let end = defaults.object(forKey: Key.playingEnd) as? Date, start <= end
    {
      span = start...end
    }
    return WatchComplicationState(
      episodeTitle: defaults.string(forKey: Key.episodeTitle) ?? "",
      podcastTitle: defaults.string(forKey: Key.podcastTitle) ?? "",
      progress: defaults.double(forKey: Key.progress),
      isPlaying: defaults.bool(forKey: Key.isPlaying),
      playingSpan: span
    )
  }

  static func write(_ state: WatchComplicationState) {
    guard let defaults else { return }
    defaults.set(state.episodeTitle, forKey: Key.episodeTitle)
    defaults.set(state.podcastTitle, forKey: Key.podcastTitle)
    defaults.set(state.progress, forKey: Key.progress)
    defaults.set(state.isPlaying, forKey: Key.isPlaying)
    defaults.set(state.playingSpan?.lowerBound, forKey: Key.playingStart)
    defaults.set(state.playingSpan?.upperBound, forKey: Key.playingEnd)
  }
}
