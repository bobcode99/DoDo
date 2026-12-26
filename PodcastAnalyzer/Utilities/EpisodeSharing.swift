//
//  EpisodeSharing.swift
//  PodcastAnalyzer
//
//  What "Share Episode" shares, wherever it is tapped.
//

import Foundation

@MainActor
enum EpisodeSharing {
  /// Opens the share sheet with the episode's Apple Podcasts link, or its audio
  /// file when there is none.
  @discardableResult
  static func share(title: String, guid: String?, audioURL: String?) -> Task<Void, Never> {
    Task {
      let link = await appleLink(title: title, guid: guid) ?? audioURL
      guard !Task.isCancelled, let link, let url = URL(string: link) else { return }
      PlatformShareSheet.share(url: url)
    }
  }

  /// Nil when the directory has no match, or takes longer than anyone waits for
  /// a share sheet.
  static func appleLink(title: String, guid: String?) async -> String? {
    let service = ApplePodcastService()
    return await withTaskGroup(of: String?.self) { group in
      group.addTask { try? await service.getAppleEpisodeLink(episodeTitle: title, episodeGuid: guid) }
      group.addTask {
        try? await Task.sleep(for: .seconds(5))
        return nil
      }
      let link = await group.next().flatMap { $0 }
      group.cancelAll()
      return link
    }
  }
}
