//
//  ActiveDownloadRow.swift
//  PodcastAnalyzer
//
//  Row with cancel button for an in-progress download.
//

import SwiftUI

struct ActiveDownloadRow: View {
  let episode: DownloadingEpisode

  var body: some View {
    HStack(spacing: 12) {
      CachedArtworkImage(urlString: episode.imageURL, size: 56, cornerRadius: 8)

      VStack(alignment: .leading, spacing: 4) {
        Text(episode.episodeTitle)
          .font(.subheadline)
          .fontWeight(.medium)
          .lineLimit(2)

        Text(episode.podcastTitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      Spacer()

      // Apple-style: tap the ring to cancel (stop symbol inside), no numbers.
      if case .finishing = episode.state {
        ProgressView()
          .scaleEffect(0.7)
          .frame(width: 22, height: 22)
      } else {
        Button {
          DownloadManager.shared.cancelDownload(
            episodeTitle: episode.episodeTitle,
            podcastTitle: episode.podcastTitle
          )
        } label: {
          LiveDownloadProgressRing(episodeKey: episode.id, size: 22, lineWidth: 2.5, symbol: "stop.fill")
            .frame(width: 44, height: 44, alignment: .trailing)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cancel Download")
      }
    }
    .padding(.vertical, 4)
  }
}
