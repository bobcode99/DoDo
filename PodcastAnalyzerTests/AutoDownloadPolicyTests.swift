import Foundation
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite struct AutoDownloadPolicyTests {
  @Test func rawValueRoundTrips() {
    for policy in [AutoDownloadPolicy.useDefault] + AutoDownloadPolicy.choices {
      #expect(AutoDownloadPolicy(rawValue: policy.rawValue) == policy)
    }
    #expect(AutoDownloadPolicy(rawValue: "enabled") == .useDefault)
  }

  @Test func coversItsWindow() {
    let now = Date()
    let latest = AutoDownloadPolicy.latest(2)
    #expect(latest.covers(title: "a", pubDate: nil, latestTitles: ["a", "b"], now: now))
    #expect(!latest.covers(title: "c", pubDate: now, latestTitles: ["a", "b"], now: now))

    let week = AutoDownloadPolicy.days(7)
    #expect(week.covers(title: "x", pubDate: now.addingTimeInterval(-6 * 86_400), latestTitles: [], now: now))
    #expect(!week.covers(title: "x", pubDate: now.addingTimeInterval(-8 * 86_400), latestTitles: [], now: now))
    #expect(!week.covers(title: "x", pubDate: nil, latestTitles: [], now: now))

    #expect(AutoDownloadPolicy.allNew.covers(title: "x", pubDate: nil, latestTitles: [], now: now))
    #expect(!AutoDownloadPolicy.off.covers(title: "x", pubDate: now, latestTitles: [], now: now))
  }
}
