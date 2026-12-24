//
//  FeedHealthTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Feed health")
struct FeedHealthTests {
  private let day: TimeInterval = 86_400

  private func makeShow() -> PodcastInfoModel {
    PodcastInfoModel(
      podcastInfo: PodcastInfo(
        title: "Show", description: nil, episodes: [], rssUrl: "https://example.com/feed.xml",
        imageURL: "", language: "en"),
      lastUpdated: .now)
  }

  @Test("A feed is reported only after failing for three days")
  func reportsAfterGrace() {
    let show = makeShow()
    let start = Date(timeIntervalSince1970: 1_000_000)

    show.recordFeedFailure(PodcastServiceError.httpStatus(500), at: start)
    show.recordFeedFailure(PodcastServiceError.httpStatus(500), at: start + 2.9 * day)
    #expect(show.feedProblem == nil)

    show.recordFeedFailure(PodcastServiceError.httpStatus(410), at: start + 3 * day)
    #expect(show.feedProblem == .removed)
    #expect(show.feedFailingSince == start)
  }

  @Test("One answer from the feed starts the count again")
  func successClears() {
    let show = makeShow()
    let start = Date(timeIntervalSince1970: 1_000_000)
    show.recordFeedFailure(PodcastServiceError.notRSS, at: start)
    show.recordFeedFailure(PodcastServiceError.notRSS, at: start + 5 * day)
    #expect(show.feedProblem == .notAFeed)

    show.recordFeedSuccess()
    #expect(show.feedProblem == nil)

    show.recordFeedFailure(PodcastServiceError.notRSS, at: start + 6 * day)
    #expect(show.feedProblem == nil)
  }

  @Test("Being offline or cancelled doesn't count against a feed")
  func ignoresOwnFailures() {
    let show = makeShow()
    show.recordFeedFailure(CancellationError())
    show.recordFeedFailure(URLError(.cancelled))
    show.recordFeedFailure(URLError(.notConnectedToInternet))
    #expect(show.feedFailingSince == nil)

    #expect(FeedProblem(URLError(.cannotFindHost)) == .unreachable)
    #expect(FeedProblem(PodcastServiceError.httpStatus(404)) == .removed)
    #expect(FeedProblem(PodcastServiceError.httpStatus(503)) == .unreachable)
  }

  @Test("An HTML page in place of the feed reads as not a feed")
  func htmlPage() async {
    let page = Data("<!doctype html>\n<html><head><meta charset=\"utf-8\" /></head><body></body></html>".utf8)
    do {
      _ = try await PodcastRssService().parseRSSPodcast(from: page, rssUrl: "https://example.com/feed.xml")
      Issue.record("An HTML page parsed as a feed")
    } catch {
      #expect(FeedProblem(error) == .notAFeed)
    }
  }
}

@Observable
private final class Counter {
  var value = 0
  var unrelated = 0
  @ObservationIgnored var token: ObservationTracking.Token?
}

@MainActor
@Suite("Continuous observation")
struct ObserveChangesTests {
  /// Waits for `condition`, since a busy test run can delay delivery.
  private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<500 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }

  @Test("A change made right after registering isn't lost")
  func reportsImmediateChange() async {
    let counter = Counter()
    var latest: Int?
    counter.token = observeChanges { _ = counter.value } perform: { latest = counter.value }
    counter.value = 1
    #expect(await eventually { latest == 1 })
    counter.token = nil
  }

  @Test("Reports every change to what was read, until the token goes")
  func reportsUntilReleased() async {
    let counter = Counter()
    var seen: [Int] = []
    counter.token = observeChanges {
      _ = counter.value
    } perform: {
      seen.append(counter.value)
      // Reading and writing here must not start another round.
      counter.unrelated += 1
    }
    // A second observer that stays, to know when a round has gone by.
    var witness: [Int] = []
    let other = Counter()
    other.token = observeChanges {
      _ = counter.value
      _ = counter.unrelated
    } perform: {
      witness.append(counter.value)
    }

    #expect(await eventually { seen == [0] && !witness.isEmpty })
    counter.value = 1
    #expect(await eventually { seen == [0, 1] })
    counter.value = 2
    #expect(await eventually { seen == [0, 1, 2] })

    witness = []
    counter.unrelated = 100
    #expect(await eventually { !witness.isEmpty })
    #expect(seen == [0, 1, 2])

    counter.token = nil
    counter.value = 3
    #expect(await eventually { witness.last == 3 })
    #expect(seen == [0, 1, 2])
    other.token = nil
  }
}
