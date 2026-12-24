//
//  TopPodcastRow.swift
//  PodcastAnalyzer
//
//  Created by Bob on 2026/3/14.
//

import SwiftData
import SwiftUI

struct TopPodcastRow: View {
  /// One chart column at iPhone width, more where each still fits a full row.
  static let columns = [GridItem(.adaptive(minimum: minimumWidth), spacing: columnSpacing)]
  private nonisolated static let minimumWidth: CGFloat = 280
  private nonisolated static let columnSpacing: CGFloat = 16

  /// How many of `columns` fit a grid this wide.
  nonisolated static func columnCount(width: CGFloat) -> Int {
    max(Int((width + columnSpacing) / (minimumWidth + columnSpacing)), 1)
  }

  let podcast: AppleRSSPodcast
  let rank: Int
  let isSubscribed: Bool
  let onSubscribe: () -> Void

  @Environment(\.zoomNamespace) private var zoomNamespace
  /// Room for a three-digit rank; charts go to 200.
  @ScaledMetric(relativeTo: .headline) private var rankWidth: CGFloat = 34

  var body: some View {
    NavigationLink(value: podcast) {
      HStack(spacing: 12) {
        // Rank
        Text("\(rank)")
          .font(.headline)
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.7)
          .foregroundStyle(.secondary)
          .frame(width: rankWidth)

        // Artwork - using CachedAsyncImage for better performance
        CachedArtworkImage(urlString: podcast.safeArtworkUrl, size: 56, cornerRadius: 8)

        // Info
        VStack(alignment: .leading, spacing: 2) {
          Text(podcast.name)
            .font(.subheadline)
            .fontWeight(.medium)
            .lineLimit(1)
            .foregroundStyle(.primary)

          Text(podcast.artistName)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)

          if let genres = podcast.genres, let first = genres.first {
            Text(first.name)
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
        }

        Spacer()

        if isSubscribed {
          Image(systemName: "checkmark")
            .font(.subheadline)
            .fontWeight(.semibold)
            .foregroundStyle(.green)
            .accessibilityLabel("Subscribed")
        }

        Image(systemName: "chevron.right")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .padding(.vertical, 8)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .zoomSource(id: podcast.id, in: zoomNamespace)
    .contextMenu {
      // View episodes
      NavigationLink(value: podcast) {
        Label("View Episodes", systemImage: "list.bullet")
      }

      Divider()

      // Subscribe
      if isSubscribed {
        Label("Already Subscribed", systemImage: "checkmark.circle.fill")
          .foregroundStyle(.green)
      } else {
        Button {
          onSubscribe()
        } label: {
          Label("Subscribe", systemImage: "plus.circle")
        }
      }

      // View on Apple Podcasts
      if let url = URL(string: podcast.url) {
        Link(destination: url) {
          Label("View on Apple Podcasts", systemImage: "link")
        }
      }

      Divider()

      // Copy name
      Button {
        PlatformClipboard.string = podcast.name
      } label: {
        Label("Copy Name", systemImage: "doc.on.doc")
      }

      // Share
      if let url = URL(string: podcast.url) {
        Button {
          PlatformShareSheet.share(url: url)
        } label: {
          Label("Share", systemImage: "square.and.arrow.up")
        }
      }
    }
    // Not a sibling: a grid would give it a column of its own.
    .overlay(alignment: .bottom) { Divider() }
  }
}
