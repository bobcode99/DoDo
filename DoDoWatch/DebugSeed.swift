//
//  DebugSeed.swift
//  DoDoWatch
//
//  Puts two shows and two Up Next items in the store so the watch has
//  something to draw.
//
//  Exists because the watch simulator cannot reliably hold an iCloud sign-in,
//  and without one nothing arrives from CloudKit — which is where every screen
//  in this app gets its data. Debug builds only, and only when explicitly
//  asked for:
//
//      xcrun simctl launch <udid> com.jn.PodcastAnalyzer.watchkitapp -seedWatchDemoData
//

#if DEBUG

import Foundation
import SwiftData

enum DebugSeed {
  private static let launchArgument = "-seedWatchDemoData"

  static var isRequested: Bool {
    CommandLine.arguments.contains(launchArgument)
  }

  /// Inserts a single well-known public feed, and only into an empty store —
  /// so it can never overwrite records that arrived from CloudKit.
  @MainActor
  static func apply(to context: ModelContext) {
    guard isRequested else { return }

    // Home's cards need Up Next, which otherwise only a paired phone supplies.
    if ((try? context.fetchCount(FetchDescriptor<QueueItemModel>())) ?? 0) == 0 {
      let episodes = [
        PlaybackEpisode(
          id: "Accidental Tech Podcast\u{1F}Demo Episode", title: "Demo Episode",
          podcastTitle: "Accidental Tech Podcast", audioURL: "https://example.com/demo.mp3",
          imageURL: "https://cdn.atp.fm/artwork", pubDate: .now, duration: 5400),
        PlaybackEpisode(
          id: "The Talk Show\u{1F}Another Demo", title: "Another Demo",
          podcastTitle: "The Talk Show", audioURL: "https://example.com/demo2.mp3",
          pubDate: .now.addingTimeInterval(-86_400), duration: 3600),
      ]
      for (position, episode) in episodes.enumerated() {
        context.insert(QueueItemModel(from: episode, position: position))
      }
    }

    let existing = (try? context.fetchCount(FetchDescriptor<SubscribedPodcastModel>())) ?? 0
    guard existing == 0 else { return }

    // Two rows with different `latestEpisodeDate`s, so the Shows list's
    // recency ordering and its relative-date subtitle are both visible without
    // an iCloud sign-in.
    let seeds: [(rss: String, title: String, image: String, daysAgo: Int)] = [
      ("https://atp.fm/rss", "Accidental Tech Podcast", "https://cdn.atp.fm/artwork", 2),
      ("https://feeds.simplecast.com/xKJ93w_9", "The Talk Show", "", 11),
    ]
    for seed in seeds {
      context.insert(
        SubscribedPodcastModel(
          rssUrl: seed.rss,
          title: seed.title,
          imageURL: seed.image,
          latestEpisodeDate: Calendar.current.date(
            byAdding: .day, value: -seed.daysAgo, to: .now)
        )
      )
    }
    try? context.save()
  }
}

#endif
