//
//  MacMiniPlayerBar.swift
//  PodcastAnalyzer
//
//  The Mac's mini player: a glass capsule that floats over the page.
//

#if os(macOS)
import SwiftUI

struct MacMiniPlayerBar: View {
  @Binding var showExpandedPlayer: Bool
  private var audioManager: AudioManager { .shared }
  @State private var playerViewModel = ExpandedPlayerViewModel()

  var body: some View {
    HStack(spacing: 16) {
      PlayerControlsView(viewModel: playerViewModel, style: .compact)

      if let episode = audioManager.currentEpisode {
        Button { showExpandedPlayer = true } label: {
          CachedArtworkImage(urlString: episode.imageURL, size: 40, cornerRadius: 8)
        }
        .buttonStyle(.plain)
        .help("Show full player")
        .accessibilityLabel("Show full player")

        VStack(alignment: .leading, spacing: 4) {
          Button { showExpandedPlayer = true } label: {
            HStack(spacing: 6) {
              Text(episode.title)
                .fontWeight(.medium)
                .layoutPriority(1)
              Text(episode.podcastTitle)
                .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .help(episode.title)

          HStack(spacing: 8) {
            MacMiniPlayerProgressBar()
            MacMiniPlayerTimeLabel()
          }
        }
      }

      Menu {
        // Routed through setPlaybackRate so the player and saved rate stay in step.
        Picker("Playback Speed", selection: Binding(
          get: { audioManager.playbackRate },
          set: { audioManager.setPlaybackRate($0) }
        )) {
          ForEach(Formatters.playbackSpeeds, id: \.self) { speed in
            Text(Formatters.formatSpeed(speed)).tag(speed)
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
      } label: {
        Text(Formatters.formatSpeed(audioManager.playbackRate))
          .font(.subheadline.weight(.medium))
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("Playback speed")
    }
    .padding(.horizontal, 20)
    .frame(height: Self.height)
    .glassEffect(.regular, in: .capsule)
    .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
  }

  static let height: CGFloat = 60
}

extension View {
  /// Lets the end of a page scroll clear of the floating player. Goes on every
  /// page: set on the navigation stack, it doesn't reach the pushed ones.
  func clearsMiniPlayer() -> some View {
    safeAreaPadding(.bottom, AudioManager.shared.currentEpisode == nil ? 0 : MacMiniPlayerBar.height + 28)
  }
}

// MARK: - Isolated progress bar

/// Reads `currentTime`/`duration` only inside this view so the high-frequency
/// time-observer ticks re-render just the bar, not the whole MacMiniPlayerBar.
private struct MacMiniPlayerProgressBar: View {
  @State private var isHovering = false
  @State private var isDragging = false
  @State private var dragProgress: Double = 0
  private var audioManager: AudioManager { .shared }

  private var progressPercentage: Double {
    guard audioManager.duration > 0 else { return 0 }
    return audioManager.currentTime / audioManager.duration
  }

  var body: some View {
    GeometryReader { geometry in
      let currentProgress = isDragging ? dragProgress : progressPercentage

      ZStack(alignment: .leading) {
        Rectangle()
          .fill(.quaternary)

        Rectangle()
          .fill(.tint)
          .frame(width: geometry.size.width * currentProgress)
      }
      .clipShape(.capsule)
      .frame(height: isHovering || isDragging ? 6 : 3)
      .frame(maxHeight: .infinity)
      .contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            isDragging = true
            dragProgress = max(0, min(1, value.location.x / geometry.size.width))
          }
          .onEnded { value in
            let finalProgress = max(0, min(1, value.location.x / geometry.size.width))
            audioManager.seek(to: finalProgress * audioManager.duration)
            isDragging = false
          }
      )
    }
    // Taller than the line it draws, so there is something to grab.
    .frame(height: 14)
    .onHover { isHovering = $0 }
    .animation(.easeInOut(duration: 0.15), value: isHovering)
    .accessibilityElement()
    .accessibilityLabel("Playback position")
    .accessibilityValue(Text("\(Formatters.formatPlaybackTime(audioManager.currentTime)) of \(Formatters.formatPlaybackTime(audioManager.duration))"))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: audioManager.skipForward()
      case .decrement: audioManager.skipBackward()
      @unknown default: break
      }
    }
  }
}

// MARK: - Isolated time label

/// Isolates the per-tick "elapsed / total" text so it doesn't invalidate the
/// surrounding controls on every time-observer update.
private struct MacMiniPlayerTimeLabel: View {
  private var audioManager: AudioManager { .shared }

  var body: some View {
    Text("\(Formatters.formatPlaybackTime(audioManager.currentTime)) / \(Formatters.formatPlaybackTime(audioManager.duration))")
      .font(.system(size: 11))
      .foregroundStyle(.secondary)
      .monospacedDigit()
      .fixedSize()
  }
}

#Preview {
  AudioManager.shared.currentEpisode = PlaybackEpisode(
    id: "preview", title: "EP727 A title long enough to run out of room", podcastTitle: "Daily Tech",
    audioURL: "https://example.com/a.mp3")
  AudioManager.shared.currentTime = 1200
  AudioManager.shared.duration = 3061
  return List(0..<30, id: \.self) { Text("Row \($0)") }
    .clearsMiniPlayer()
    .overlay(alignment: .bottom) {
      MacMiniPlayerBar(showExpandedPlayer: .constant(false))
        .frame(maxWidth: 620)
        .padding(16)
    }
    .frame(width: 760, height: 420)
}

#endif
