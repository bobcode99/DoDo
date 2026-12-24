//
//  NowPlayingWidget.swift
//  PodcastAnalyzerWidget
//
//  Now Playing widget showing current episode with artwork and playback control.
//  Uses .widgetURL for background navigation and Button(intent:) for play/pause isolation.
//  Uses contentMarginsDisabled() for full-bleed artwork; widgetContentMargins for overlay content.
//

import AppIntents
import SwiftUI
import WidgetKit

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension Image {
  init?(artworkData: Data) {
    #if canImport(UIKit)
    guard let image = UIImage(data: artworkData) else { return nil }
    self.init(uiImage: image)
    #elseif canImport(AppKit)
    guard let image = NSImage(data: artworkData) else { return nil }
    self.init(nsImage: image)
    #else
    return nil
    #endif
  }
}

// MARK: - Widget Entry

struct NowPlayingEntry: TimelineEntry {
  let date: Date
  let playbackData: WidgetPlaybackData?
  /// Artwork image data loaded from shared container at timeline creation time
  let artworkData: Data?

  static var placeholder: NowPlayingEntry {
    NowPlayingEntry(
      date: Date.now,
      playbackData: WidgetPlaybackData(
        episodeTitle: "Episode Title",
        podcastTitle: "Podcast Name",
        imageURL: nil,
        audioURL: nil,
        currentTime: 300,
        duration: 1800,
        isPlaying: true,
        lastUpdated: Date.now
      ),
      artworkData: nil
    )
  }

  static var empty: NowPlayingEntry {
    NowPlayingEntry(date: Date.now, playbackData: nil, artworkData: nil)
  }
}

// MARK: - Configuration Intent (required by AppIntentTimelineProvider)

struct NowPlayingConfiguration: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Now Playing"
  static let description: IntentDescription = "Shows the currently playing podcast episode."
}

// MARK: - Timeline Provider (iOS 17+ async)

struct NowPlayingProvider: AppIntentTimelineProvider {
  typealias Entry = NowPlayingEntry
  typealias Intent = NowPlayingConfiguration

  func placeholder(in context: Context) -> NowPlayingEntry {
    .placeholder
  }

  func snapshot(for configuration: NowPlayingConfiguration, in context: Context) async -> NowPlayingEntry {
    if context.isPreview {
      return .placeholder
    }
    return createEntry()
  }

  func timeline(for configuration: NowPlayingConfiguration, in context: Context) async -> Timeline<NowPlayingEntry> {
    let entry = createEntry()

    // Paused / empty: nothing moves on its own — the app pushes
    // WidgetCenter.reloadTimelines() on every play/pause/episode change, so a
    // slow fallback refresh is enough (frequent .after() just burns the
    // ~40-70/day WidgetKit reload budget and gets throttled anyway).
    guard let data = entry.playbackData, data.isPlaying else {
      return Timeline(entries: [entry], policy: .after(Date.now.addingTimeInterval(30 * 60)))
    }

    // Playing: pre-render one entry per minute with an extrapolated playhead so
    // the progress bar advances between reloads at zero budget cost — WidgetKit
    // swaps entries from a single timeline for free.
    // ponytail: extrapolates at 1× — playbackRate isn't in the shared payload;
    // add it there if 1.5×/2× listeners notice the bar lagging.
    let now = Date.now
    let remainingMinutes = max(Int((data.duration - data.currentTime) / 60), 0)
    let horizon = min(remainingMinutes + 1, 30)
    let entries = (0...horizon).map { minute -> NowPlayingEntry in
      let offset = TimeInterval(minute * 60)
      let extrapolated = WidgetPlaybackData(
        episodeTitle: data.episodeTitle,
        podcastTitle: data.podcastTitle,
        imageURL: data.imageURL,
        audioURL: data.audioURL,
        currentTime: min(data.currentTime + offset, data.duration),
        duration: data.duration,
        isPlaying: true,
        lastUpdated: data.lastUpdated
      )
      return NowPlayingEntry(
        date: now.addingTimeInterval(offset),
        playbackData: extrapolated,
        artworkData: entry.artworkData
      )
    }
    return Timeline(entries: entries, policy: .after(now.addingTimeInterval(TimeInterval(horizon * 60))))
  }

  /// Keeps the last episode however old it is, so the widget offers it to
  /// resume instead of going blank after a few idle days.
  private func createEntry() -> NowPlayingEntry {
    guard var data = WidgetDataManager.readPlaybackData() else { return .empty }
    // The app rewrites this every 5 s while it plays, so an older "playing"
    // means the app was killed mid-episode.
    if data.isPlaying, Date.now.timeIntervalSince(data.lastUpdated) > 60 {
      data.isPlaying = false
    }
    let artworkData = WidgetDataManager.readArtworkData(for: data.imageURL)
    return NowPlayingEntry(date: Date.now, playbackData: data, artworkData: artworkData)
  }
}

// MARK: - Entry View Router

struct NowPlayingWidgetEntryView: View {
  var entry: NowPlayingEntry
  @Environment(\.widgetFamily) var family

  var body: some View {
    switch family {
    case .systemSmall:
      SmallWidgetView(entry: entry)
    case .systemMedium:
      MediumWidgetView(entry: entry)
    default:
      SmallWidgetView(entry: entry)
    }
  }
}

// MARK: - Small Widget View
// Full-bleed artwork + gradient, overlay content uses widgetContentMargins for safe placement

struct SmallWidgetView: View {
  let entry: NowPlayingEntry
  @Environment(\.widgetContentMargins) private var margins

  var body: some View {
    if let data = entry.playbackData {
      VStack(spacing: 0) {
        // Play/pause button — top-right
        HStack {
          Spacer()
          if data.isPlaying {
            Button(intent: PausePlaybackIntent()) {
              ZStack {
                Circle()
                  .fill(.black.opacity(0.38))
                  .frame(width: 34, height: 34)
                Image(systemName: "pause.fill")
                  .font(.system(size: 13, weight: .bold))
                  .foregroundStyle(.white)
              }
              .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Pause")
          } else {
            Button(intent: ResumePlaybackIntent()) {
              ZStack {
                Circle()
                  .fill(.black.opacity(0.38))
                  .frame(width: 34, height: 34)
                Image(systemName: "play.fill")
                  .font(.system(size: 13, weight: .bold))
                  .foregroundStyle(.white)
                  .offset(x: 1)
              }
              .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play")
          }
        }

        Spacer()

        // Episode info — bottom-left
        HStack(alignment: .bottom) {
          VStack(alignment: .leading, spacing: 2) {
            Text(data.episodeTitle)
              .font(.caption)
              .fontWeight(.semibold)
              .lineLimit(2)
              .foregroundStyle(.white)
              .shadow(color: .black.opacity(0.4), radius: 2, x: 0, y: 1)

            Text(data.podcastTitle)
              .font(.caption2)
              .foregroundStyle(.white.opacity(0.8))
              .lineLimit(1)
              .shadow(color: .black.opacity(0.4), radius: 2, x: 0, y: 1)
          }
          Spacer()
        }
      }
      .padding(margins)
      .widgetURL(data.episodeDetailURL)
      // Artwork is the container background, not content: tinted / clear Home
      // Screen modes replace the background with glass but draw content images
      // as flat tint — the cover turned into a solid block behind the text.
      .containerBackground(for: .widget) {
        ZStack {
          artworkBackground
          LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .center, endPoint: .bottom)
        }
      }
    } else {
      EmptyWidgetView()
    }
  }

  @ViewBuilder
  private var artworkBackground: some View {
    if let artworkData = entry.artworkData, let image = Image(artworkData: artworkData) {
      image
        .resizable()
        .aspectRatio(contentMode: .fill)
    } else {
      LinearGradient(
        colors: [Color(white: 0.18), Color(white: 0.10)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
      .overlay {
        Image(systemName: "headphones")
          .font(.system(size: 32))
          .foregroundStyle(.white.opacity(0.25))
      }
    }
  }
}

// MARK: - Medium Widget View
// Blurred cover fills the background; the cover itself, the episode and the
// transport controls sit on top, inside widgetContentMargins.

struct MediumWidgetView: View {
  let entry: NowPlayingEntry
  @Environment(\.widgetContentMargins) private var margins

  var body: some View {
    if let data = entry.playbackData {
      HStack(spacing: 14) {
        // A square slot the cover fills, so a .fill image can't widen the row.
        Color.clear
          .aspectRatio(1, contentMode: .fit)
          .overlay { artwork }
          .clipShape(.rect(cornerRadius: 12))
          .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: 2) {
          Text(data.podcastTitle)
            .font(.caption)
            .foregroundStyle(.white.opacity(0.75))
            .lineLimit(1)

          Text(data.episodeTitle)
            .font(.subheadline)
            .fontWeight(.semibold)
            .foregroundStyle(.white)
            .lineLimit(2)

          Spacer(minLength: 6)

          HStack(spacing: 6) {
            progressBar(data.progress)

            Text("\(Duration.seconds(max(data.duration - data.currentTime, 0)), format: .units(allowed: [.hours, .minutes], width: .abbreviated)) left")
              .font(.caption2)
              .monospacedDigit()
              .foregroundStyle(.white.opacity(0.75))
              .lineLimit(1)
              .fixedSize()
          }

          // The buttons' 44 pt targets reach past their 36 pt circles without
          // taking more height, which the smallest widget doesn't have.
          controls(isPlaying: data.isPlaying)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.vertical, -4)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(margins)
      .widgetURL(data.episodeDetailURL)
      .containerBackground(for: .widget) {
        background
      }
    } else {
      EmptyWidgetView()
    }
  }

  private func progressBar(_ progress: Double) -> some View {
    Capsule()
      .fill(.white.opacity(0.25))
      .frame(height: 4)
      .overlay(alignment: .leading) {
        GeometryReader { geo in
          Capsule()
            .fill(.white)
            .frame(width: geo.size.width * progress)
        }
      }
      .accessibilityHidden(true)
  }

  private func controls(isPlaying: Bool) -> some View {
    HStack(spacing: 0) {
      Button(intent: SkipBackwardIntent()) {
        controlSymbol("gobackward", size: 15)
      }
      .accessibilityLabel("Skip Backward")

      Group {
        if isPlaying {
          Button(intent: PausePlaybackIntent()) {
            playPauseSymbol("pause.fill")
          }
          .accessibilityLabel("Pause")
        } else {
          Button(intent: ResumePlaybackIntent()) {
            playPauseSymbol("play.fill")
          }
          .accessibilityLabel("Play")
        }
      }

      Button(intent: SkipForwardIntent()) {
        controlSymbol("goforward", size: 15)
      }
      .accessibilityLabel("Skip Forward")
    }
    .buttonStyle(.plain)
  }

  private func controlSymbol(_ name: String, size: CGFloat) -> some View {
    Image(systemName: name)
      .font(.system(size: size, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: 40, height: 44)
  }

  private func playPauseSymbol(_ name: String) -> some View {
    Image(systemName: name)
      .font(.system(size: 15, weight: .bold))
      .foregroundStyle(.black)
      .frame(width: 36, height: 36)
      .background(.white, in: .circle)
      .frame(width: 44, height: 44)
  }

  @ViewBuilder
  private var artwork: some View {
    if let artworkData = entry.artworkData, let image = Image(artworkData: artworkData) {
      image
        .resizable()
        // Tinted Home Screen: keep the cover legible instead of a flat tint block.
        .widgetAccentedRenderingMode(.accentedDesaturated)
        .aspectRatio(contentMode: .fill)
    } else {
      Color(white: 0.22)
        .overlay {
          Image(systemName: "headphones")
            .font(.system(size: 28))
            .foregroundStyle(.white.opacity(0.4))
        }
    }
  }

  /// The cover, blurred and darkened so white text reads on any artwork.
  /// Tinted and clear Home Screen modes swap this for glass.
  @ViewBuilder
  private var background: some View {
    if let artworkData = entry.artworkData, let image = Image(artworkData: artworkData) {
      image
        .resizable()
        .aspectRatio(contentMode: .fill)
        .blur(radius: 40)
        .overlay(.black.opacity(0.45))
    } else {
      LinearGradient(
        colors: [Color(white: 0.20), Color(white: 0.08)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    }
  }
}

// MARK: - Empty Widget View

struct EmptyWidgetView: View {
  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: "headphones")
        .font(.title)
        .foregroundStyle(.blue.opacity(0.6))
      Text("No Episode Playing")
        .font(.caption)
        .foregroundStyle(.secondary)
      Text("Open app to start listening")
        .font(.caption2)
        .foregroundStyle(.secondary.opacity(0.8))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .widgetURL(URL(string: "podcastanalyzer://library"))
    .containerBackground(.fill.tertiary, for: .widget)
  }
}

// MARK: - Widget Configuration

struct NowPlayingWidget: Widget {
  let kind: String = "NowPlayingWidget"

  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: kind, intent: NowPlayingConfiguration.self, provider: NowPlayingProvider()) { entry in
      NowPlayingWidgetEntryView(entry: entry)
    }
    .configurationDisplayName("Now Playing")
    .description("Shows the currently playing podcast episode with progress.")
    .supportedFamilies([.systemSmall, .systemMedium])
    .contentMarginsDisabled()
  }
}

// MARK: - Previews

#Preview("Small", as: .systemSmall) {
  NowPlayingWidget()
} timeline: {
  NowPlayingEntry.placeholder
  NowPlayingEntry.empty
}

#Preview("Medium", as: .systemMedium) {
  NowPlayingWidget()
} timeline: {
  NowPlayingEntry.placeholder
  NowPlayingEntry.empty
}
