//
//  DownloadedPodcastCell.swift
//  PodcastAnalyzer
//

import SwiftUI

struct DownloadedPodcastCell: View {
  let title: String
  let imageURL: String?
  let downloadCount: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      PodcastGridArtwork(imageURL: imageURL ?? "")

      Text(title)
        .font(.caption)
        .fontWeight(.medium)
        .lineLimit(2)
        .foregroundStyle(.primary)

      Text("\(downloadCount) downloaded")
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
  }
}
