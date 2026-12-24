//
//  MiniPlayerBar.swift
//  PodcastAnalyzer
//
//  Compact mini player bar that shows at bottom of TabView
//

#if os(iOS)
import SwiftData
import SwiftUI

/// Navigation state for expanded player -> main nav transitions
enum ExpandedPlayerNavigation: Equatable {
  case none
  case episodeDetail(PodcastEpisodeInfo, podcastTitle: String, imageURL: String?, language: String?, transcript: Bool)
  case podcastEpisodeList(PodcastInfoModel)

  static func == (lhs: ExpandedPlayerNavigation, rhs: ExpandedPlayerNavigation) -> Bool {
    switch (lhs, rhs) {
    case (.none, .none):
      return true
    case let (.episodeDetail(e1, t1, i1, _, tr1), .episodeDetail(e2, t2, i2, _, tr2)):
      return e1.title == e2.title && t1 == t2 && i1 == i2 && tr1 == tr2
    case let (.podcastEpisodeList(p1), .podcastEpisodeList(p2)):
      return p1.id == p2.id
    default:
      return false
    }
  }
}

struct MiniPlayerBar: View {
  var navigation: NotificationNavigationManager = .shared
  @Environment(\.tabNavigationCoordinator) private var coordinator
  // Access singleton directly without @State to avoid unnecessary observation overhead
  private var audioManager: AudioManager { .shared }
  @State private var showExpandedPlayer = false
  @State private var deferredNavigation: ExpandedPlayerNavigation = .none

  var body: some View {
    VStack(spacing: 0) {
      // Progress bar (hidden or 0 if not playing). Isolated into its own view
      // so the high-frequency currentTime ticks (~4×/sec during playback)
      // invalidate only the 3pt bar — not the whole accessory (artwork,
      // marquee, glass), which is drawn over every tab and otherwise
      // re-rendered on every tick, competing with navigation animations.
      MiniPlayerProgressBar()

      // Main content
      ZStack {
        Button(action: openExpandedPlayer) {
          Color.clear
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open expanded player")
        .accessibilityIdentifier("MiniPlayerBar")

        HStack(spacing: 12) {
          HStack(spacing: 12) {
            // Artwork or Placeholder
            Group {
              if let urlString = audioManager.currentEpisode?.imageURL {
                CachedArtworkImage(urlString: urlString, size: 48)
              } else {
                RoundedRectangle(cornerRadius: 8)
                  .fill(Color.gray.opacity(0.3))
                  .overlay { Image(systemName: "music.note").foregroundStyle(.secondary) }
              }
            }
            .frame(width: 48, height: 48)
            .clipShape(.rect(cornerRadius: 8))

            // Episode info
            VStack(alignment: .leading, spacing: 2) {
              // Branch rather than `?? String(localized:)`: a literal reaching
              // Text/LocalizedStringKey resolves through the environment locale,
              // and so follows the in-app language. A String fallback resolves
              // against the *system* language and stayed Chinese on a Chinese
              // device even with the app set to English.
              if let title = audioManager.currentEpisode?.title {
                MarqueeText(text: title, font: .subheadline, fontWeight: .medium)
              } else {
                Text("Not Playing")
                  .font(.subheadline)
                  .fontWeight(.medium)
                  .lineLimit(1)
              }

              if let podcastTitle = audioManager.currentEpisode?.podcastTitle {
                Text(podcastTitle)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              } else {
                Text("Select an episode to play")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            }
          }
          .allowsHitTesting(false)

          Spacer()

          // Play/Pause button. Acted on the next turn: changed inside the tap,
          // the redraw lands in the press-release animation and the old and new
          // glyphs crossfade.
          Button { Task { handlePlayPauseAction() } } label: {
            Image(systemName: audioManager.isPlaying ? "pause.fill" : "play.fill")
              .font(.title2)
              .foregroundStyle(.primary)
              .frame(width: 44, height: 44)
              .contentShape(.rect)
          }
          .accessibilityLabel(audioManager.isPlaying ? "Pause" : "Play")
          .disabled(!canPlay)
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .glassEffect(Glass.regular)
    }
    // The system gives the accessory a fixed height, like the tab bar beside
    // it. Set before the sheet, so the player's own text still grows.
    .dynamicTypeSize(...DynamicTypeSize.xLarge)
    .sheet(isPresented: $showExpandedPlayer, onDismiss: handleExpandedPlayerDismissed) {
      ExpandedPlayerView(
        onNavigateToEpisodeDetail: { episode, podcastTitle, imageURL, language, transcript in
          deferredNavigation = .episodeDetail(
            episode, podcastTitle: podcastTitle, imageURL: imageURL, language: language, transcript: transcript)
        },
        onNavigateToPodcast: { podcast in
          deferredNavigation = .podcastEpisodeList(podcast)
        }
      )
      .presentationSizing(.player)
      // No detents: the sheet stays one fixed size (a card on iPad, full on
      // iPhone), so a downward drag can only dismiss. `.resizes` hands that
      // drag to the sheet instead of to the player's scroll view.
      .presentationContentInteraction(.resizes)
    }
    // `initial`: a control or widget that launches the app asks before the bar
    // is on screen.
    .onChange(of: navigation.shouldExpandPlayer, initial: true) { _, shouldExpand in
      if shouldExpand {
        navigation.shouldExpandPlayer = false
        if audioManager.currentEpisode != nil {
          showExpandedPlayer = true
        }
      }
    }
  }

  // MARK: - Play/Pause Action

  private var canPlay: Bool {
    audioManager.currentEpisode != nil || !audioManager.queue.isEmpty
      || audioManager.nextUnplayedCandidate != nil
  }

  private func openExpandedPlayer() {
    guard audioManager.currentEpisode != nil else { return }
    showExpandedPlayer = true
  }

  private func handlePlayPauseAction() {
    // Case 1: Currently playing - just pause
    if audioManager.isPlaying {
      audioManager.pause()
      return
    }

    // Case 2: Has current episode - resume
    if audioManager.currentEpisode != nil {
      audioManager.resume()
      return
    }

    // Case 3: Nothing loaded - start Up Next
    audioManager.playUpNext()
  }

  private func handleExpandedPlayerDismissed() {
    guard deferredNavigation != .none else { return }
    let navigation = deferredNavigation
    deferredNavigation = .none

    switch navigation {
    case .none:
      break
    case let .episodeDetail(episode, podcastTitle, imageURL, language, true):
      coordinator?.activeRouter.push(
        EpisodeTranscriptRoute(
          episode: episode,
          podcastTitle: podcastTitle,
          fallbackImageURL: imageURL,
          podcastLanguage: language
        )
      )
    case let .episodeDetail(episode, podcastTitle, imageURL, language, false):
      coordinator?.activeRouter.push(
        EpisodeDetailRoute(
          episode: episode,
          podcastTitle: podcastTitle,
          fallbackImageURL: imageURL,
          podcastLanguage: language
        )
      )
    case let .podcastEpisodeList(podcastModel):
      coordinator?.activeRouter.push(
        PodcastBrowseRoute(podcastModel: podcastModel)
      )
    }
  }
}

// MARK: - Isolated progress bar

/// Reads `currentTime`/`duration` only inside this 3pt bar, so the periodic
/// time-observer ticks (~4×/sec during playback) re-render just this view
/// instead of the whole MiniPlayerBar accessory.
private struct MiniPlayerProgressBar: View {
  private var audioManager: AudioManager { .shared }

  private var progress: Double {
    guard audioManager.duration > 0 else { return 0 }
    return min(max(audioManager.currentTime / audioManager.duration, 0), 1)
  }

  var body: some View {
    ProgressView(value: progress)
      .progressViewStyle(.linear)
      .frame(height: 3)
      .opacity(audioManager.currentEpisode == nil ? 0 : 1)
      .accessibilityLabel("Playback position")
      .accessibilityHidden(audioManager.currentEpisode == nil)
  }
}

// MARK: - Preview

#Preview {
  MiniPlayerBar()
}
#endif
