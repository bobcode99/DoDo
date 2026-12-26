//
//  EpisodeKeyUtils.swift
//  PodcastAnalyzer
//
//  The composite key that links an episode to its download, progress,
//  transcript and queue rows on every device.
//

import Foundation

nonisolated enum EpisodeKeyUtils {
  /// Unit Separator, which no title contains.
  static let delimiter = "\u{1F}"

  static func makeKey(podcastTitle: String, episodeTitle: String) -> String {
    "\(podcastTitle)\(delimiter)\(episodeTitle)"
  }

  static func parseKey(_ episodeKey: String) -> (podcastTitle: String, episodeTitle: String)? {
    guard let separator = episodeKey.range(of: delimiter) else { return nil }
    return (String(episodeKey[..<separator.lowerBound]), String(episodeKey[separator.upperBound...]))
  }
}
