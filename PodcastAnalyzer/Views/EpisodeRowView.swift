//
//  EpisodeRowView.swift
//  PodcastAnalyzer
//
//  Created by Bob on 2026/1/9.
//

import SwiftData
import SwiftUI

#if os(iOS)
import UIKit
#endif

struct EpisodeRowView: View {
  /// Set once at the app root from UserDefaults, not read per row — see
  /// EpisodeRowAppearance.swift.
  @Environment(\.episodeRowPlayButtonEdge) private var playButtonEdge
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  let episode: PodcastEpisodeInfo
  let podcastTitle: String
  let fallbackImageURL: String?
  let podcastLanguage: String
  let downloadManager: DownloadManager
  let episodeModel: EpisodeDownloadModel?
  var showArtwork: Bool = true
  /// The list holds episodes of several shows, so the row names its show and
  /// its menu leads there.
  let mixesShows: Bool
  let onToggleStar: () -> Void
  let onDownload: () -> Void
  let onDeleteRequested: () -> Void
  let onTogglePlayed: () -> Void
  /// Optional Apple-Podcasts-style "Remove from Up Next" action.
  /// Nil for rows outside Up Next; the swipe button is hidden when nil.
  let onRemoveFromUpNext: (() -> Void)?

  /// When non-nil, this pre-computed download state is used instead of reading
  /// directly from DownloadManager. Pass this from a parent that already has the
  /// state (e.g. EpisodeListView reads it once per refresh, not on every tick).
  /// This prevents every row from re-rendering on every download progress update.
  let precomputedDownloadState: DownloadState?

  /// Transcript / AI-analysis presence, batched by the parent. Both are backed
  /// by SwiftData fetches, so a parent that lists many rows of one podcast
  /// (EpisodeListView) resolves them once for the whole feed and hands the
  /// answer down. nil = no snapshot available (Library views), resolve lazily.
  let precomputedHasTranscript: Bool?
  let precomputedHasAIAnalysis: Bool?

  /// Primary initializer for PodcastEpisodeInfo (used in EpisodeListView)
  init(
    episode: PodcastEpisodeInfo,
    podcastTitle: String,
    fallbackImageURL: String?,
    podcastLanguage: String,
    downloadManager: DownloadManager = DownloadManager.shared,
    episodeModel: EpisodeDownloadModel? = nil,
    precomputedDownloadState: DownloadState? = nil,
    precomputedHasTranscript: Bool? = nil,
    precomputedHasAIAnalysis: Bool? = nil,
    showArtwork: Bool = true,
    onToggleStar: @escaping () -> Void,
    onDownload: @escaping () -> Void,
    onDeleteRequested: @escaping () -> Void,
    onTogglePlayed: @escaping () -> Void,
    onRemoveFromUpNext: (() -> Void)? = nil
  ) {
    self.episode = episode
    self.podcastTitle = podcastTitle
    self.fallbackImageURL = fallbackImageURL
    self.podcastLanguage = podcastLanguage
    self.downloadManager = downloadManager
    self.episodeModel = episodeModel
    self.precomputedDownloadState = precomputedDownloadState
    self.precomputedHasTranscript = precomputedHasTranscript
    self.precomputedHasAIAnalysis = precomputedHasAIAnalysis
    self.showArtwork = showArtwork
    self.mixesShows = false
    self.onToggleStar = onToggleStar
    self.onDownload = onDownload
    self.onDeleteRequested = onDeleteRequested
    self.onTogglePlayed = onTogglePlayed
    self.onRemoveFromUpNext = onRemoveFromUpNext
  }

  /// Convenience initializer for LibraryEpisode (used in Library views)
  init(
    libraryEpisode: LibraryEpisode,
    downloadManager: DownloadManager = DownloadManager.shared,
    episodeModel: EpisodeDownloadModel? = nil,
    showArtwork: Bool = true,
    mixesShows: Bool = true,
    onToggleStar: @escaping () -> Void,
    onDownload: @escaping () -> Void,
    onDeleteRequested: @escaping () -> Void,
    onTogglePlayed: @escaping () -> Void,
    onRemoveFromUpNext: (() -> Void)? = nil
  ) {
    self.episode = libraryEpisode.episodeInfo
    self.podcastTitle = libraryEpisode.podcastTitle
    self.fallbackImageURL = libraryEpisode.imageURL
    self.podcastLanguage = libraryEpisode.language
    self.downloadManager = downloadManager
    self.episodeModel = episodeModel
    self.precomputedDownloadState = nil
    // Library views list episodes across many podcasts, so there is no
    // per-podcast snapshot to hand down — these rows resolve status themselves.
    self.precomputedHasTranscript = nil
    self.precomputedHasAIAnalysis = nil
    self.showArtwork = showArtwork
    self.mixesShows = mixesShows
    self.onToggleStar = onToggleStar
    self.onDownload = onDownload
    self.onDeleteRequested = onDeleteRequested
    self.onTogglePlayed = onTogglePlayed
    self.onRemoveFromUpNext = onRemoveFromUpNext
  }

  @Environment(\.modelContext) private var modelContext
  /// Singleton accessor — only used inside action closures (playAction,
  /// contextMenu.playNext). The reactive playing-indicator subview observes
  /// `isPlaying` / `currentEpisode` itself, so reading `.shared` here does
  /// not register the row as an audio-manager dependency.
  private var audioManager: AudioManager { .shared }
  /// Resolved status. Seeded from the parent's batched snapshots when it has
  /// them; otherwise filled in once from `.onAppear`, same fallback shape as
  /// `precomputedDownloadState`. Both underlying checks are SwiftData fetches,
  /// so resolving them per row cost two fetches for every row that appeared —
  /// twenty on the main thread during a Library → EpisodeList push.
  @State private var resolvedHasCaptions = false
  @State private var resolvedHasAIAnalysis = false

  // MARK: - Download state
  //
  // PERFORMANCE: Do NOT read downloadManager.downloadStates here as a computed property.
  // That makes this view a dependency of the @Observable downloadStates dictionary,
  // causing every row to re-render on every download progress tick.
  //
  // Instead, `precomputedDownloadState` is passed from the parent (e.g. EpisodeListView
  // snapshots the state once per row). When nil (Library views with already-downloaded
  // episodes), we fall back to a lazy one-time read via statusChecker.
  //
  // The statusChecker is only used for non-hot-path properties (episodeKey, hasCaptions).
  // It is NOT accessed during body evaluation for download state.

  private var downloadState: DownloadState {
    if let precomputed = precomputedDownloadState { return precomputed }
    return downloadManager.getDownloadState(
      episodeTitle: episode.title,
      podcastTitle: podcastTitle
    )
  }

  private var isDownloaded: Bool {
    if case .downloaded = downloadState { return true }
    return false
  }

  private var episodeKey: String {
    EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episode.title)
  }

  private var isStarred: Bool { episodeModel?.isStarred ?? false }
  private var isCompleted: Bool { episodeModel?.isCompleted ?? false }
  private var playbackProgress: Double { episodeModel?.progress ?? 0 }

  private var episodeImageURL: String {
    episode.imageURL ?? fallbackImageURL ?? ""
  }

  private static let artworkSize: CGFloat = 64
  private static let artworkSpacing: CGFloat = 12

  /// Lines the controls up with the title, except where large text needs the
  /// whole width.
  private var controlsIndent: CGFloat {
    showArtwork && !dynamicTypeSize.isAccessibilitySize ? Self.artworkSize + Self.artworkSpacing : 0
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      NavigationLink(value: EpisodeDetailRoute(
        episode: episode,
        podcastTitle: podcastTitle,
        fallbackImageURL: fallbackImageURL,
        podcastLanguage: podcastLanguage
      )) {
        HStack(alignment: .top, spacing: Self.artworkSpacing) {
          if showArtwork {
            episodeThumbnail
          }
          episodeInfo
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .navigationLinkIndicatorVisibility(.hidden)

      controls
        .padding(.leading, controlsIndent)
        .padding(.top, dynamicTypeSize.isAccessibilitySize ? 6 : 0)
    }
    // The controls are 44pt tall around smaller glyphs, which is already most
    // of the space the bottom needs, until large text fills them.
    .padding(.top, 10)
    .padding(.bottom, dynamicTypeSize.isAccessibilitySize ? 10 : 2)
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      trailingSwipeActions
    }
    .swipeActions(edge: .leading, allowsFullSwipe: true) {
      leadingSwipeActions
    }
    .contextMenu {
      contextMenuContent
    }
    .onAppear {
      // Only when the parent had no batched snapshot to give us — both of
      // these are SwiftData fetches, so a list of one podcast's episodes
      // resolves them once up front instead of twice per appearing row.
      guard precomputedHasTranscript == nil || precomputedHasAIAnalysis == nil else { return }
      let checker = EpisodeStatusChecker(
        episodeTitle: episode.title,
        podcastTitle: podcastTitle,
        audioURL: episode.audioURL
      )
      if precomputedHasTranscript == nil {
        resolvedHasCaptions = checker.hasTranscript
      }
      if precomputedHasAIAnalysis == nil {
        resolvedHasAIAnalysis = checker.hasAIAnalysis(in: modelContext)
      }
    }
  }

  @ViewBuilder
  private var episodeThumbnail: some View {
    ZStack(alignment: .bottomTrailing) {
      // Using CachedAsyncImage for better performance
      CachedArtworkImage(urlString: episodeImageURL, size: Self.artworkSize, cornerRadius: 8)

      // Audio-manager observation is isolated inside this subview so the
      // whole row doesn't re-render on every isPlaying / currentTime tick.
      EpisodeRowPlayingIndicator(
        episodeTitle: episode.title,
        podcastTitle: podcastTitle
      )
    }
  }

  // Every line is reserved whether or not it has content, so all rows are the
  // same height. `reservesSpace` rather than a fixed frame so the budget still
  // scales with Dynamic Type.
  private var episodeInfo: some View {
    VStack(alignment: .leading, spacing: 4) {
      EpisodeMetadataLine(podcastTitle: mixesShows ? podcastTitle : nil, date: episode.pubDate)

      Text(episode.title)
        .font(.subheadline)
        .fontWeight(.semibold)
        .lineLimit(2, reservesSpace: true)
        .foregroundStyle(.primary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private var controls: some View {
    // The two controls swap ends. Both branches are leaves, so a flip costs one
    // teardown when the user changes the setting — nothing during scroll.
    HStack(spacing: 6) {
      if playButtonEdge == .leading {
        playPill
      } else {
        ellipsisMenu
      }

      EpisodeStatusIcons(
        episodeKey: episodeKey,
        isStarred: isStarred,
        downloadState: downloadState,
        hasTranscript: precomputedHasTranscript ?? resolvedHasCaptions,
        hasAIAnalysis: precomputedHasAIAnalysis ?? resolvedHasAIAnalysis,
        isCompleted: isCompleted
      )
      .font(.caption2)

      Spacer()

      if playButtonEdge == .leading {
        ellipsisMenu
      } else {
        playPill
      }
    }
  }

  /// Play button with progress — uses live audio manager state.
  private var playPill: some View {
    LivePlaybackButton(
      episodeTitle: episode.title,
      podcastTitle: podcastTitle,
      duration: knownDuration,
      lastPlaybackPosition: episodeModel?.lastPlaybackPosition ?? 0,
      playbackProgress: playbackProgress,
      isCompleted: isCompleted,
      onPlay: playAction,
      style: .compact,
      isDisabled: episode.audioURL == nil
    )
  }

  private var knownDuration: TimeInterval? {
    if let measured = episodeModel?.duration, measured > 0 { return measured }
    return episode.duration.map(TimeInterval.init)
  }

  private var ellipsisMenu: some View {
    Menu {
      contextMenuContent
    } label: {
      Image(systemName: "ellipsis")
        .font(.body)
        .foregroundStyle(.secondary)
        // 44x44 is Apple's minimum touch target; the glyph stays visually the
        // same size, the hit area around it grows to meet it.
        // At the row's edge, not centred in the target, so it lines up.
        .frame(width: 44, height: 44, alignment: playButtonEdge == .leading ? .trailing : .leading)
        .contentShape(.rect)
    }
    .accessibilityLabel("Episode options")
    .buttonStyle(.plain)
  }

  @ViewBuilder
  private var contextMenuContent: some View {
    EpisodeMenuActions(
      goToShow: mixesShows ? { showRoute } : nil,
      isStarred: isStarred,
      isCompleted: isCompleted,
      downloadState: downloadState,
      audioURL: episode.audioURL,
      onToggleStar: onToggleStar,
      onTogglePlayed: onTogglePlayed,
      onDownload: onDownload,
      onCancelDownload: {
        downloadManager.cancelDownload(
          episodeTitle: episode.title,
          podcastTitle: podcastTitle
        )
      },
      onDeleteDownload: onDeleteRequested,
      onShare: {
        EpisodeSharing.share(title: episode.title, guid: episode.guid, audioURL: episode.audioURL)
      },
      onPlayNext: {
        guard let playbackEpisode else { return }
        audioManager.playNext(playbackEpisode)
      },
      onAddToQueue: {
        guard let playbackEpisode else { return }
        audioManager.addToQueue(playbackEpisode)
      },
      onRemoveFromUpNext: onRemoveFromUpNext
    )
  }

  private var showRoute: PodcastBrowseRoute? {
    let title = podcastTitle
    let shows = (try? modelContext.fetch(
      FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.title == title }))) ?? []
    // A show once opened from search can be stored next to the followed one.
    return (shows.first(where: \.isSubscribed) ?? shows.first).map { PodcastBrowseRoute(podcastModel: $0) }
  }

  /// Queue shape of this row. `nil` when the episode has no audio URL, which
  /// is the same guard every queue action needs.
  private var playbackEpisode: PlaybackEpisode? {
    guard let audioURL = episode.audioURL else { return nil }
    return PlaybackEpisode(
      id: episodeKey,
      title: episode.title,
      podcastTitle: podcastTitle,
      audioURL: audioURL,
      imageURL: episode.imageURL ?? fallbackImageURL,
      episodeDescription: episode.podcastEpisodeDescription,
      pubDate: episode.pubDate,
      duration: episode.duration,
      guid: episode.guid
    )
  }

  @ViewBuilder
  private var trailingSwipeActions: some View {
    if let onRemoveFromUpNext {
      Button(role: .destructive, action: onRemoveFromUpNext) {
        Label("Remove", systemImage: "minus.circle")
      }
      .tint(.gray)
    }

    Button(action: onToggleStar) {
      Label(
        isStarred ? "Unstar" : "Star",
        systemImage: isStarred ? "star.fill" : "star"
      )
    }
    .tint(.yellow)

    if isDownloaded {
      Button(role: .destructive, action: onDeleteRequested) {
        Label("Delete", systemImage: "trash")
      }
    } else if case .downloading = downloadState {
      Button(action: {
        downloadManager.cancelDownload(
          episodeTitle: episode.title,
          podcastTitle: podcastTitle
        )
      }) {
        Label("Cancel", systemImage: "xmark.circle")
      }
      .tint(.orange)
    } else if case .finishing = downloadState {
      Button(action: {}) {
        Label("Saving", systemImage: "arrow.down.circle.dotted")
      }
      .tint(.gray)
      .disabled(true)
    } else if episode.audioURL != nil {
      Button(action: onDownload) {
        Label("Download", systemImage: "arrow.down.circle")
      }
      .tint(.blue)
    }
  }

  @ViewBuilder
  private var leadingSwipeActions: some View {
    Button(action: onTogglePlayed) {
      Label(
        isCompleted ? "Unplayed" : "Played",
        systemImage: isCompleted
          ? "arrow.counterclockwise" : "checkmark.circle"
      )
    }
    .tint(.green)
  }

  private func playAction() {
    guard let audioURL = episode.audioURL else { return }

    let imageURL = episode.imageURL ?? fallbackImageURL ?? ""

    let playbackEpisode = PlaybackEpisode(
      id: episodeKey,
      title: episode.title,
      podcastTitle: podcastTitle,
      audioURL: audioURL,
      imageURL: imageURL,
      episodeDescription: episode.podcastEpisodeDescription,
      pubDate: episode.pubDate,
      duration: episode.duration,
      guid: episode.guid
    )

    audioManager.play(episode: playbackEpisode, audioURL: audioURL, imageURL: imageURL)
  }
}

// MARK: - Playing Indicator

private struct EpisodeRowPlayingIndicator: View {
  @ScaledMetric private var glyphSize: Double = 12
  let episodeTitle: String
  let podcastTitle: String

  private var audioManager: AudioManager { .shared }
  @Environment(\.appAccentColor) private var accent

  private var isPlayingThisEpisode: Bool {
    guard let currentEpisode = audioManager.currentEpisode else { return false }
    return currentEpisode.title == episodeTitle
      && currentEpisode.podcastTitle == podcastTitle
  }

  var body: some View {
    if isPlayingThisEpisode {
      Image(systemName: audioManager.isPlaying ? "waveform" : "pause.fill")
        .font(.system(size: glyphSize).bold())
        .foregroundStyle(.white)
        .padding(4)
        // The monochrome default would put the white glyph on white glass.
        .glassEffect(.regular.tint(accent ?? .black), in: .rect(cornerRadius: 4))
        .padding(4)
    }
  }
}
