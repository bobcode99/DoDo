//
//  PodcastGridCell.swift
//  PodcastAnalyzer
//
//  One artwork tile in the Library podcast grid.
//

import Nuke
import NukeUI
import SwiftUI

struct PodcastGridCell: View {
  let item: PodcastGridItem

  private var latestEpisodeDate: String? {
    guard let date = item.latestEpisodeDate else { return nil }
    return Formatters.formatRelativeDate(date, locale: Formatters.appLocale)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      PodcastGridArtwork(imageURL: item.imageURL)
        .overlay(alignment: .topTrailing) {
          if item.feedProblem != nil { FeedProblemBadge() }
        }

      Text(item.title)
        .font(.caption)
        .fontWeight(.medium)
        .lineLimit(2, reservesSpace: true)
        .foregroundStyle(.primary)

      // Reserves the date row's height even when a podcast has no episodes
      // yet, so every cell in a grid row bottoms out at the same height
      // instead of the shorter ones leaving a gap under the artwork.
      Text(latestEpisodeDate ?? " ")
        .font(.caption)
        .foregroundStyle(.secondary)
        .opacity(latestEpisodeDate == nil ? 0 : 1)
    }
  }
}

/// A show's square cover, as wide as its grid column.
struct PodcastGridArtwork: View {
  let imageURL: String

  /// Downsample to a grid-cell-sized thumbnail instead of decoding the full-res
  /// CDN artwork (up to ~3000px) into memory per cell — that full decode was the
  /// scroll/cold-load lag. ~200pt @3x ≈ 600px, sharp for a half-screen cell.
  private var request: ImageRequest? {
    guard !imageURL.isEmpty,
          let url = URL(string: AppleArtworkURL.canonical(imageURL))
    else { return nil }
    var request = ImageRequest(url: url)
    request.processors = [
      ImageProcessors.Resize(
        size: CGSize(width: 200, height: 200),
        unit: .points,
        contentMode: .aspectFill,
        crop: true,
        upscale: false
      )
    ]
    return request
  }

  var body: some View {
    LazyImage(request: request) { state in
      if let image = state.image {
        image.resizable().aspectRatio(contentMode: .fill)
      } else {
        // Spinner only while loading — offline, a failed load spun forever.
        Color.gray.opacity(0.2)
          .overlay { if state.isLoading { ProgressView().scaleEffect(0.5) } }
      }
    }
    .aspectRatio(1, contentMode: .fit)
    .clipShape(.rect(cornerRadius: 10))
    .clipped()
  }
}

/// Marks a show whose feed has stopped answering, over its artwork.
struct FeedProblemBadge: View {
  var body: some View {
    Image(systemName: "exclamationmark.triangle.fill")
      .font(.caption)
      .foregroundStyle(.white)
      .padding(6)
      .background(.orange, in: .circle)
      .padding(6)
      .accessibilityLabel("Can't Update")
  }
}
