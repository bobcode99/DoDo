//
//  NowPlayingSnippetView.swift
//  PodcastAnalyzer
//
//  The card Siri and Shortcuts show for "What's Playing".
//

import AppIntents
import SwiftUI

struct NowPlayingSnippetView: View {
  let episode: PlaybackEpisode?
  let isPlaying: Bool
  let artwork: PlatformImage?

  private static func image(_ artwork: PlatformImage) -> Image {
    #if os(iOS)
    Image(uiImage: artwork)
    #else
    Image(nsImage: artwork)
    #endif
  }

  var body: some View {
    if let episode {
      VStack(spacing: 16) {
        HStack(spacing: 12) {
          if let artwork {
            Self.image(artwork)
              .resizable()
              .aspectRatio(contentMode: .fill)
              .frame(width: 64, height: 64)
              .clipShape(.rect(cornerRadius: 10))
              .accessibilityHidden(true)
          }
          VStack(alignment: .leading, spacing: 4) {
            Text(episode.title)
              .font(.headline)
              .lineLimit(2)
            Text(episode.podcastTitle)
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          Spacer(minLength: 0)
        }

        HStack(spacing: 32) {
          Button("Skip Backward", systemImage: "gobackward", intent: SkipBackwardIntent())
          Button(
            isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill",
            intent: PlayPauseIntent()
          )
          .font(.title)
          Button("Skip Forward", systemImage: "goforward", intent: SkipForwardIntent())
        }
        .labelStyle(.iconOnly)
        .font(.title2)
        .buttonStyle(.plain)
      }
      .padding()
    } else {
      ContentUnavailableView("Nothing Playing", systemImage: "waveform")
    }
  }
}
