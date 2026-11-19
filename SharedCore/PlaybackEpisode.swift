//
//  PlaybackEpisode.swift
//  PodcastAnalyzer
//
//  The episode shape playback works in, as opposed to the RSS snapshot
//  (`PodcastEpisodeInfo`) or the persisted row (`EpisodeDownloadModel`).
//

import Foundation

nonisolated struct PlaybackEpisode: Identifiable, Codable, Sendable, Equatable {
  let id: String
  let title: String
  let podcastTitle: String
  let audioURL: String
  var imageURL: String?
  var episodeDescription: String?
  var pubDate: Date?
  var duration: Int?
  var guid: String?
}
