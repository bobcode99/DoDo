//
//  PodcastInfoModel+FeedHealth.swift
//  PodcastAnalyzer
//
//  Remembers when a show's feed stopped answering, so a dead feed can be told
//  apart from a show that simply hasn't published.
//

import Foundation
import SwiftData

/// Why a feed can't be refreshed, from the show's side of the connection.
nonisolated enum FeedProblem: String {
  /// The server says the feed was removed.
  case removed
  /// Something answers at the address, but it isn't a podcast feed.
  case notAFeed
  case unreachable

  /// Nil when the error says nothing about the feed: the refresh was cancelled
  /// or this device is offline.
  init?(_ error: any Error) {
    switch error {
    case is CancellationError:
      return nil
    case let error as URLError:
      switch error.code {
      case .cancelled, .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
        .internationalRoamingOff, .callIsActive:
        return nil
      default:
        self = .unreachable
      }
    case PodcastServiceError.httpStatus(404), PodcastServiceError.httpStatus(410):
      self = .removed
    case PodcastServiceError.notRSS, PodcastServiceError.parsingFailed:
      self = .notAFeed
    default:
      self = .unreachable
    }
  }

  @MainActor var explanation: String {
    switch self {
    case .removed: String.appLocalized("The publisher removed this feed.")
    case .notAFeed: String.appLocalized("This address no longer returns a podcast feed.")
    case .unreachable: String.appLocalized("The server isn't responding.")
    }
  }
}

extension PodcastInfoModel {
  /// How long a feed has to keep failing before the app says so. Servers go
  /// down for an evening, and a hotel's sign-in page fails every feed at once.
  private static let failureGrace: TimeInterval = 3 * 86_400

  /// Nil until the feed has failed for long enough to tell the user.
  var feedProblem: FeedProblem? {
    guard let feedFailingSince, let feedLastFailure,
          feedLastFailure.timeIntervalSince(feedFailingSince) >= Self.failureGrace
    else { return nil }
    return feedProblemRaw.flatMap(FeedProblem.init(rawValue:)) ?? .unreachable
  }

  func recordFeedSuccess() {
    guard feedFailingSince != nil else { return }
    feedFailingSince = nil
    feedLastFailure = nil
    feedProblemRaw = nil
  }

  func recordFeedFailure(_ error: any Error, at date: Date = .now) {
    guard let problem = FeedProblem(error) else { return }
    if feedFailingSince == nil { feedFailingSince = date }
    feedLastFailure = date
    feedProblemRaw = problem.rawValue
  }

  /// Follows the show at a new address, once a feed is known to answer there.
  @MainActor
  func moveFeed(to address: String) async throws {
    let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let modelContext else { throw SwiftDataError.missingModelContext }
    let sameAddress = FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.rssUrl == address })
    guard try modelContext.fetchCount(sameAddress) == 0 else { throw FeedMoveError.addressInUse }
    _ = try await PodcastRssService().fetchPodcast(from: address)

    // iCloud mirrors a subscription by its address, so the old one has to be
    // dropped there before the show takes the new one.
    let wasSubscribed = isSubscribed
    setSubscribed(false)
    rssUrl = address
    httpCacheHeader = nil
    recordFeedSuccess()
    setSubscribed(wasSubscribed)
    try modelContext.save()
  }
}

enum FeedMoveError: Error {
  /// Another show in the library already has this address.
  case addressInUse
}
