//
//  TrendingEpisodesPagedView.swift
//  PodcastAnalyzer
//
//  Created by JunNianLo on 2026/5/16.
//

import SwiftData
import SwiftUI

/// Horizontal paged scroll: each page shows 3 compact episode rows stacked
/// vertically. Apple Podcasts "Top Episodes" style with artwork, rank, title,
/// and metadata. Row sizing is set by `TrendingEpisodeRow` (compact density).
struct TrendingEpisodesPagedView: View {
  let episodes: [ApplePodcastService.TrendingEpisode]

  /// Three rows of text that grow with Dynamic Type; a fixed height let them
  /// overlap at the largest accessibility sizes.
  static let baseHeight: CGFloat = 210
  @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = TrendingEpisodesPagedView.baseHeight

  /// Three rows; the grid flows items column-by-column so the visible layout
  /// is `1 4 7 10 …` / `2 5 8 11 …` / `3 6 9 12 …`.
  private let rows: [GridItem] = Array(
    repeating: GridItem(.flexible(minimum: 56), spacing: 4),
    count: 3
  )

  /// How much of the next column should be visible so the horizontal-scroll
  /// affordance is discoverable. Sized to reveal the rank (18pt) + spacing
  /// (10pt) + the full 40pt artwork + a small breathing margin so the album
  /// art of the next-column episode reads clearly.
  private let peekWidth: CGFloat = 80
  private let columnSpacing: CGFloat = 16

  var body: some View {
    ScrollView(.horizontal) {
      LazyHGrid(rows: rows, spacing: columnSpacing) {
        ForEach(episodes.enumerated(), id: \.element.id) { index, episode in
          TrendingEpisodeRowWithNav(episode: episode, rank: index + 1)
            .containerRelativeFrame(.horizontal) { length, _ in
              // Whole columns fill the viewport minus a peekWidth slice reserved
              // for the artwork of the next one: one column on an iPhone, more
              // where each still gets about an iPhone's width.
              let columns = max((length / 320).rounded(.down), 1)
              return max((length - peekWidth - columnSpacing * (columns - 1)) / columns, 240)
            }
        }
      }
      .scrollTargetLayout()
      .padding(.horizontal, HomeLayout.inset)
    }
    .scrollTargetBehavior(.viewAligned)
    .scrollIndicators(.never)
    .frame(height: height)
  }
}
