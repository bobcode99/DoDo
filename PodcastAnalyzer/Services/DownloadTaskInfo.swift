//
//  DownloadTaskInfo.swift
//  PodcastAnalyzer
//

import Foundation

/// What a download task carries in its `taskDescription`, which the system keeps
/// with the task across relaunches.
nonisolated struct DownloadTaskInfo: Codable, Equatable, Sendable {
  let podcastTitle: String
  let episodeTitle: String
  let language: String
  var transcriptURL: String?
  var transcriptType: String?
  let requestedByUser: Bool

  var episodeKey: String {
    EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
  }

  var taskDescription: String? {
    (try? JSONEncoder().encode(self)).flatMap { String(bytes: $0, encoding: .utf8) }
  }
}

nonisolated extension DownloadTaskInfo {
  init?(taskDescription: String?) {
    guard let taskDescription,
          let info = try? JSONDecoder().decode(Self.self, from: Data(taskDescription.utf8))
    else { return nil }
    self = info
  }
}
