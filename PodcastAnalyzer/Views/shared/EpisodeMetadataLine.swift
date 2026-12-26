//
//  EpisodeMetadataLine.swift
//  PodcastAnalyzer
//
//  The small line above an episode's title: show and date, or only the date
//  where every episode is from one show.
//

import SwiftUI

struct EpisodeMetadataLine: View {
  /// Nil on a page that is about one show.
  let podcastTitle: String?
  let date: Date?

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    // Side by side, a long show name gives way and the date stays whole. The
    // largest sizes have no room for both on one line.
    let isStacked = dynamicTypeSize.isAccessibilitySize
    let layout = isStacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
      : AnyLayout(HStackLayout(spacing: 4))
    layout {
      if let podcastTitle {
        Text(podcastTitle)
          .lineLimit(1)
        if !isStacked, date != nil {
          Text(verbatim: "·")
            .accessibilityHidden(true)
        }
      }
      // Reserved even without a date, so every row is the same height.
      Text(date.map(Formatters.formatEpisodeDate) ?? "")
        .lineLimit(1, reservesSpace: true)
        .layoutPriority(1)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }
}
