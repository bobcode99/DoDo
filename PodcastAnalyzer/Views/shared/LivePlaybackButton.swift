//
//  LivePlaybackButton.swift
//  PodcastAnalyzer
//

import SwiftUI

/// Unified play button that shows live playback state by directly observing the audio manager.
/// Falls back to SwiftData values when the episode is not currently playing.
@MainActor
struct LivePlaybackButton: View {
  /// Only the `.compact` style honours this — it is the one used in episode
  /// rows, where the default pill is under the 44pt tap target. Read from the
  /// environment (set once at the app root) rather than UserDefaults, so a
  /// long list does not pay one observer per row.
  @Environment(\.episodeRowPlayButtonSize) private var compactSize
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  /// How much the user's text size enlarges the pill.
  @ScaledMetric(relativeTo: .caption2) private var textScale: CGFloat = 1

  // MARK: - Episode Identity

  /// Episode title for matching with audio manager
  let episodeTitle: String
  /// Podcast title for matching with audio manager
  let podcastTitle: String

  // MARK: - Episode Metadata (fallback when not playing)

  /// Length in seconds: the player's own measurement when there is one, else the feed's.
  let duration: TimeInterval?
  /// Last saved playback position from SwiftData
  var lastPlaybackPosition: TimeInterval = 0
  /// Saved progress (0.0 to 1.0) from SwiftData
  var playbackProgress: Double = 0
  /// Whether the episode has been completed
  var isCompleted: Bool = false

  // MARK: - Actions

  /// Action to perform when play/pause button is tapped
  let onPlay: () -> Void

  // MARK: - Style

  /// Visual style variant
  var style: ButtonStyle = .compact

  /// Whether the button should be disabled (e.g., no audio URL)
  var isDisabled: Bool = false

  enum ButtonStyle {
    case compact      // For list rows (smaller, capsule shape)
    case iconOnly     // Icon + duration only, capsule with semantic color
    case prominent    // The main action of a page: full width, with a word
  }

  // MARK: - Live State from AudioManager

  private var audioManager: AudioManager { .shared }

  /// Unique key for this episode (matches episodeKey format)
  private var episodeKey: String {
    EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
  }

  /// Whether this episode is currently loaded in the audio manager
  private var isCurrentEpisode: Bool {
    audioManager.currentEpisode?.id == episodeKey
  }

  /// Whether this episode is currently playing
  private var isPlayingThisEpisode: Bool {
    isCurrentEpisode && audioManager.isPlaying
  }

  /// Live progress - from audio manager if playing, otherwise from SwiftData
  private var liveProgress: Double {
    if isCurrentEpisode, audioManager.duration > 0 {
      return audioManager.currentTime / audioManager.duration
    }
    return playbackProgress
  }

  /// Normalized progress used for UI display. Prefer deriving from actual position
  /// and duration so stale saved ratios do not show progress when position is 0:00.
  private var displayProgress: Double {
    if let totalSeconds = liveDuration, totalSeconds > 0 {
      let normalized = livePosition / totalSeconds
      return min(max(normalized, 0), 1)
    }
    return min(max(liveProgress, 0), 1)
  }

  /// Live position - from audio manager if playing, otherwise from SwiftData
  private var livePosition: TimeInterval {
    if isCurrentEpisode {
      return audioManager.currentTime
    }
    return lastPlaybackPosition
  }

  /// Live duration - from audio manager if playing, otherwise from metadata
  private var liveDuration: TimeInterval? {
    if isCurrentEpisode, audioManager.duration > 0 {
      return audioManager.duration
    }
    return duration
  }

  /// Computed duration text for display
  private var durationText: String? {
    guard let totalSeconds = liveDuration else { return nil }
    return Formatters.formatDuration(showsPlaybackProgress ? totalSeconds - livePosition : totalSeconds)
  }

  // MARK: - Body

  var body: some View {
    switch style {
    case .compact:
      compactButton
    case .iconOnly:
      iconOnlyButton
    case .prominent:
      prominentButton
    }
  }

  private var showsPlaybackProgress: Bool {
    // Show progress as soon as playback has meaningfully started instead of
    // waiting for 1% progress, which hides the bar for ~1 minute on long episodes.
    // `isCompleted` first: Mark as Played zeroes the saved position, but a
    // marked episode that is still loaded in the player keeps reporting a live
    // `currentTime`, so the bar survived the mark without this check.
    !isCompleted && displayProgress > 0 && displayProgress < 1 && livePosition > 0
  }

  // MARK: - Compact Style (for list rows)

  private var compactButton: some View {
    let scale = compactSize.scale
    // Past this the pill no longer fits beside a row's other controls.
    let textScale = min(textScale, 2.2)
    return Button(action: onPlay) {
      HStack(spacing: 4 * scale) {
        // Icon
        playIcon(size: 9 * scale * textScale)

        // Progress bar (only show when partially played). At accessibility
        // sizes the time left needs its room.
        if showsPlaybackProgress, !dynamicTypeSize.isAccessibilitySize {
          progressBar(width: 24 * scale, height: 3 * scale)
        }

        // Duration text
        if let duration = durationText {
          Text(duration)
            .font(.system(size: 10 * scale * textScale))
            .fontWeight(.medium)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
        }
      }
      .padding(.horizontal, 8 * scale)
      .padding(.vertical, 5 * scale)
      .accentFilled(in: .capsule)
      // The pill is 22-33pt tall; this gives it a finger-sized target without
      // making the row or card taller.
      .padding(.vertical, 11)
      .contentShape(.rect)
    }
    .buttonStyle(.borderless)
    .padding(.vertical, -11)
    .disabled(isDisabled)
  }

  // MARK: - Icon Only Style (capsule with icon, progress bar, and duration)
  //
  // Tap responsiveness: every time `audioManager.currentTime` ticks, this
  // body re-evaluates, the progress bar's width and the duration text both
  // change, and any animation inherited from a parent (sheet transitions,
  // navigation, list reorder) snaps the tween onto those layout changes —
  // making the button feel laggy right after the tap. `.transaction` strips
  // the inherited animation locally so the icon flip + progress update land
  // on the next frame instead of crossfading.
  private var iconOnlyButton: some View {
    Button(action: onPlay) {
      HStack(spacing: 6) {
        playIcon(size: 14)
          .contentTransition(.identity)

        // Progress bar (only show when partially played)
        if showsPlaybackProgress {
          progressBar(width: 32, height: 3)
        }

        if let duration = durationText {
          Text(duration)
            .font(.caption)
            .fontWeight(.medium)
            .contentTransition(.identity)
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .frame(minHeight: 44)
      .accentFilled(in: .capsule)
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .transaction { $0.animation = nil }
  }

  // MARK: - Prominent Style (the episode page's main action)

  private var prominentButton: some View {
    Button(action: onPlay) {
      HStack(spacing: 8) {
        playIcon(size: 16)
          .contentTransition(.identity)
          .accessibilityHidden(true)
        Text(actionTitle)
          .fontWeight(.semibold)
        if showsPlaybackProgress, !dynamicTypeSize.isAccessibilitySize {
          progressBar(width: 40, height: 4)
        }
        if let duration = durationText {
          Text(duration)
            .monospacedDigit()
            .opacity(0.75)
            .contentTransition(.identity)
        }
      }
      .font(.body)
      .lineLimit(1)
      .minimumScaleFactor(0.6)
      .padding(.horizontal, 16)
      .frame(maxWidth: .infinity, minHeight: 50)
      .accentFilled(in: .capsule)
      .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .transaction { $0.animation = nil }
  }

  private var actionTitle: LocalizedStringKey {
    if isPlayingThisEpisode { return "Pause" }
    if isCompleted { return "Replay" }
    return showsPlaybackProgress ? "Resume" : "Play"
  }

  // MARK: - Helpers

  @ViewBuilder
  private func playIcon(size: CGFloat) -> some View {
    if isPlayingThisEpisode {
      Image(systemName: "pause.fill")
        .font(.system(size: size))
    } else if isCompleted {
      Image(systemName: "arrow.counterclockwise")
        .font(.system(size: size, weight: .bold))
        .accessibilityLabel("Replay")
    } else {
      Image(systemName: "play.fill")
        .font(.system(size: size))
    }
  }

  @ViewBuilder
  private func progressBar(width: CGFloat, height: CGFloat) -> some View {
    let clampedProgress = min(max(displayProgress, 0), 1)

    ZStack(alignment: .leading) {
      // Drawn in the label colour, which accentFilled picks to read on the fill.
      Capsule()
        .fill(.foreground.opacity(0.28))
        .frame(width: width, height: height)

      Capsule()
        .fill(.foreground)
        .frame(width: max(width * clampedProgress, height), height: height)
    }
    .accessibilityHidden(true)
  }
}

// MARK: - Convenience Initializer for LibraryEpisode

extension LivePlaybackButton {
  /// Convenience initializer for LibraryEpisode (used in UpNext, Library views)
  init(
    episode: LibraryEpisode,
    isDisabled: Bool = false,
    style: ButtonStyle = .compact,
    action: @escaping () -> Void
  ) {
    self.episodeTitle = episode.episodeInfo.title
    self.podcastTitle = episode.podcastTitle
    // Prefer savedDuration (measured by AVPlayer) for accurate "X left" text;
    // fall back to RSS duration which may be inaccurate for some podcasts.
    let rssDuration = episode.episodeInfo.duration.map { TimeInterval($0) }
    self.duration = episode.savedDuration > 0 ? episode.savedDuration : rssDuration
    self.lastPlaybackPosition = episode.lastPlaybackPosition
    self.playbackProgress = episode.progress
    self.isCompleted = episode.isCompleted
    self.isDisabled = isDisabled || episode.episodeInfo.audioURL == nil
    self.style = style
    self.onPlay = action
  }
}
