//
//  WidgetPlaybackData.swift
//  PodcastAnalyzer
//
//  Snapshot of what is playing right now. Written to App Group UserDefaults for
//  the widget (see WidgetDataManager) and sent to the watch over
//  WatchConnectivity — both want the same handful of fields, so the type lives
//  here rather than beside either transport. The widget extension compiles this
//  one file of SharedCore, for the type and for reading the App Group.
//

import Foundation

nonisolated struct WidgetPlaybackData: Codable, Sendable {
  let episodeTitle: String
  let podcastTitle: String
  let imageURL: String?
  let audioURL: String?
  let currentTime: TimeInterval
  let duration: TimeInterval
  var isPlaying: Bool
  let lastUpdated: Date
  /// When `currentTime` was reached, if that is older than `lastUpdated`: a
  /// paused phone resends the same spot long after it was listened to.
  var positionDate: Date?

  /// Progress as a value from 0.0 to 1.0
  var progress: Double {
    guard duration > 0 else { return 0 }
    return min(currentTime / duration, 1.0)
  }

  /// Whether "playing" can still be believed. The phone resends every few
  /// seconds, so an old one means it was killed or went out of range mid-episode.
  func isLive(at now: Date = .now) -> Bool {
    isPlaying && now.timeIntervalSince(lastUpdated) < 90
  }

  /// Deep link URL for widget background tap.
  /// Always routes to "nowplaying" so the app navigates to whatever episode is
  /// currently active — not the (possibly stale) episode baked into the widget entry.
  var episodeDetailURL: URL? {
    guard let audioURL, !audioURL.isEmpty else { return nil }
    return URL(string: "podcastanalyzer://nowplaying")
  }
}

// MARK: - App Group

/// Reading side of the widget's App Group data; the app adds the writing side.
nonisolated enum WidgetDataManager {
  /// App Group identifier - must match the App Group configured in Xcode
  static let appGroupIdentifier = "group.com.jn.PodcastAnalyzer"

  /// Key for storing playback data in UserDefaults
  static let playbackDataKey = "widgetPlaybackData"

  /// The `imageURL` whose artwork the shared file currently holds. The widget
  /// draws the file only when this matches its entry's `imageURL`. It used to
  /// draw whatever file was there, so while a download was in flight — or
  /// after it failed, or for an episode with no artwork — the widget paired
  /// the new episode's title with the previous show's cover.
  static let artworkSourceKey = "widgetArtworkSourceURL"

  /// Shared UserDefaults for App Group
  static var sharedDefaults: UserDefaults? {
    UserDefaults(suiteName: appGroupIdentifier)
  }

  /// Read playback data from shared UserDefaults (called from widget)
  static func readPlaybackData() -> WidgetPlaybackData? {
    guard let defaults = sharedDefaults,
          let data = defaults.data(forKey: playbackDataKey) else {
      return nil
    }

    do {
      return try JSONDecoder().decode(WidgetPlaybackData.self, from: data)
    } catch {
      return nil
    }
  }

  /// File URL for the cached widget artwork image
  static var artworkFileURL: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
      .appending(path: "widget_artwork.jpg")
  }

  /// The shared artwork, but only if it was made from `imageURL`. Otherwise
  /// (still downloading, download failed, episode has no art) nil — the
  /// placeholder beats the previous episode's cover under the new title.
  static func readArtworkData(for imageURL: String?) -> Data? {
    guard let imageURL, sharedDefaults?.string(forKey: artworkSourceKey) == imageURL,
          let fileURL = artworkFileURL else { return nil }
    return try? Data(contentsOf: fileURL)
  }
}
