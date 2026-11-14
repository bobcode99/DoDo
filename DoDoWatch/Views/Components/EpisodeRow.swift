//
//  EpisodeRow.swift
//  DoDoWatch
//
//  How one episode reads in a list: title, then played / time left / date,
//  with Saved and Downloaded marks on the trailing edge. `card` is the larger
//  Home variant that leads with the show.
//

import SwiftUI

/// Everything a row shows beyond the episode itself, gathered by `EpisodeRows`
/// from one query per list rather than one per row.
struct EpisodeStatus {
  var position: TimeInterval = 0
  var duration: TimeInterval = 0
  var isPlayed = false
  var isSaved = false
  var isDownloaded = false
  /// 0…1 while a download runs.
  var downloadFraction: Double?
}

struct EpisodeRow: View {
  enum Style { case row, card }

  let episode: WatchPlayableEpisode
  var status = EpisodeStatus()
  var style = Style.row
  var showsArtwork = true

  var body: some View {
    switch style {
    case .row:
      HStack(alignment: .top, spacing: 8) {
        if showsArtwork {
          WatchArtwork(urlString: episode.imageURL ?? "", size: 32)
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(episode.title)
            .font(.footnote.weight(.semibold))
            .lineLimit(2)
            .foregroundStyle(status.isPlayed ? .secondary : .primary)
          detailLine
        }
      }
    case .card:
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          WatchArtwork(urlString: episode.imageURL ?? "", size: 26)
          Text(episode.podcastTitle)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Text(episode.title)
          .font(.headline)
          .lineLimit(3)
        detailLine
      }
      .padding(.vertical, 4)
    }
  }

  private var detailLine: some View {
    HStack(spacing: 4) {
      if status.position > 0, !status.isPlayed {
        Image(systemName: "waveform")
          .accessibilityHidden(true)
      }
      detailText
        .lineLimit(1)
      Spacer(minLength: 0)
      if status.isSaved {
        Image(systemName: "bookmark.fill")
          .accessibilityLabel("Saved")
      }
      if let fraction = status.downloadFraction {
        ProgressView(value: fraction)
          .progressViewStyle(.circular)
          .frame(width: 14, height: 14)
          .accessibilityLabel("Downloading")
      } else if status.isDownloaded {
        Image(systemName: "arrow.down.circle.fill")
          .accessibilityLabel("Downloaded")
      }
    }
    .font(.caption2)
    .foregroundStyle(.secondary)
  }

  private var detailText: Text {
    if status.isPlayed {
      return Text("Played")
    }
    let total = status.duration > 0 ? status.duration : TimeInterval(episode.duration ?? 0)
    if status.position > 0, total > status.position {
      return Text("\(Self.minutes(total - status.position)) left")
    }
    if status.position > 0 {
      return Text("In Progress")
    }
    let length = Self.minutes(total)
    guard let pubDate = episode.pubDate else {
      return total > 0 ? Text(verbatim: length) : Text(verbatim: "")
    }
    let date = Text(pubDate, format: .dateTime.month().day())
    return total > 0 ? Text("\(date) · \(length)") : date
  }

  /// "48 min", "1 hr 5 min": the precision a wrist glance needs.
  private static func minutes(_ seconds: TimeInterval) -> String {
    Duration.seconds(max(seconds, 60)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
  }
}
