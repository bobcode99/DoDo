import Foundation
import SwiftData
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

  @Test("Downloading by hand takes over a failed automatic attempt")
  func manualDownloadIsKept() throws {
    let schema = Schema([EpisodeDownloadModel.self])
    let container = try ModelContainer(
      for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    let manager = DownloadManager.shared
    let previous = manager.modelContainer
    manager.modelContainer = container
    defer { manager.modelContainer = previous }

    let row = EpisodeDownloadModel(episodeTitle: "Kept", podcastTitle: "Auto Mark", audioURL: "")
    row.isAutoDownloaded = true
    container.mainContext.insert(row)
    try container.mainContext.save()
    func isMarked() throws -> Bool? {
      try ModelContext(container).fetch(FetchDescriptor<EpisodeDownloadModel>()).first?.isAutoDownloaded
    }

    // No audio URL, so nothing is really downloaded.
    let episode = PodcastEpisodeInfo(title: "Kept")
    manager.downloadEpisode(episode: episode, podcastTitle: "Auto Mark", requestedByUser: false)
    #expect(try isMarked() == true)
    manager.downloadEpisode(episode: episode, podcastTitle: "Auto Mark")
    #expect(try isMarked() == false)
  }
}
