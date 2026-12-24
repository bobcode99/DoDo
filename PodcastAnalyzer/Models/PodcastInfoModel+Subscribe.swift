//
//  PodcastInfoModel+Subscribe.swift
//  PodcastAnalyzer
//
//  The one way a fetched feed becomes a subscription.
//

import Foundation
import SwiftData

/// Another show with this name is followed, and one library can't hold both:
/// episode records are keyed by the show's title.
nonisolated struct ShowTitleTakenError: LocalizedError {
  var errorDescription: String? {
    String.appLocalizedNonisolated("A different show with the same name is already in your library.")
  }
}

extension ModelContext {
  /// Subscribes to a fetched feed, taking over the stored row for it when there
  /// is one, and saves. `isNew` is false when the show was already followed.
  @MainActor
  @discardableResult
  func subscribe(_ info: PodcastInfo) throws -> (podcast: PodcastInfoModel, isNew: Bool) {
    let url = info.rssUrl
    let title = info.title
    var row = try fetch(FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.rssUrl == url }))
      .max { !$0.isSubscribed && $1.isSubscribed }

    // The same name at another address. It is this show when its episodes say
    // so or its old address stopped answering. A row that was only browsed
    // holds nothing to protect.
    if row == nil,
      let twin = try fetch(FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.title == title }))
        .max(by: { !$0.isSubscribed && $1.isSubscribed })
    {
      if twin.isSubscribed && twin.feedFailingSince == nil {
        guard try twin.sharesEpisodes(with: info, in: self) else { throw ShowTitleTakenError() }
        return (twin, false)
      }
      row = twin
    }

    guard let row else {
      let podcast = insertPodcast(info)
      try save()
      SubscriptionSyncCoordinator.shared.sync(from: podcast)
      return (podcast, true)
    }
    if row.isSubscribed && row.rssUrl == url { return (row, false) }

    let oldURL = row.rssUrl
    _ = try row.mergeFeed(info, preservedKeys: episodeKeysWithUserData())
    if oldURL != url { row.httpCacheHeader = nil }
    row.lastUpdated = .now
    row.recordFeedSuccess()
    row.isSubscribed = true
    try save()
    // iCloud mirrors a subscription by its address.
    if oldURL != url { SubscriptionSyncCoordinator.shared.removeMirror(of: oldURL) }
    SubscriptionSyncCoordinator.shared.sync(from: row)
    return (row, true)
  }
}

extension PodcastInfoModel {
  fileprivate func sharesEpisodes(with info: PodcastInfo, in context: ModelContext) throws -> Bool {
    func identifiers(_ episodes: [PodcastEpisodeInfo]) -> Set<String> {
      Set(episodes.flatMap { [$0.guid, $0.audioURL].compactMap(\.self) }.filter { !$0.isEmpty })
    }
    return !identifiers(try storedEpisodes(in: context).map(\.info)).isDisjoint(with: identifiers(info.episodes))
  }
}
