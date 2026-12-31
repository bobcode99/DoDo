//
//  PlayerTranscriptView.swift
//  PodcastAnalyzer
//
//  The words being spoken, in the place of the cover. Shows the episode's
//  transcript, or writes the lines as they come when it has none.
//

import SwiftData
import SwiftUI

struct PlayerTranscriptView: View {
  let episode: PlaybackEpisode

  @State private var detail: EpisodeDetailViewModel
  @State private var isFollowing = true
  @State private var isScrolling = false
  @State private var dragStart: Double?
  @State private var wasDragged = false
  @State private var activeID: Int?
  @State private var hasLanded = false
  @State private var isStored = false
  @State private var hasAskedForFile = false
  @State private var showsLanguagePicker = false
  @State private var tappedLine = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
  @Environment(\.scenePhase) private var scenePhase
  @AppStorage(Constants.musicInQueueKey) private var isMusicOn = false

  private var live: LiveTranscriber { .shared }

  init(episode: PlaybackEpisode, info: PodcastEpisodeInfo) {
    self.episode = episode
    _detail = State(initialValue: EpisodeDetailViewModel(
      episode: info, podcastTitle: episode.podcastTitle, fallbackImageURL: episode.imageURL))
  }

  /// A feed's own transcript is on its way when there is one.
  private var needsLiveLines: Bool {
    guard !detail.hasTranscript, !isStored else { return false }
    if case .failed = detail.transcript.rssTranscriptState { return true }
    return detail.episode.transcriptURL == nil
  }

  private var sentences: [TranscriptSentence] {
    detail.hasTranscript ? detail.transcript.transcriptSentences : live.sentences
  }

  private var songs: [EpisodeSong] {
    isMusicOn ? SongFinder.shared.findings(for: episode.id)?.songs ?? [] : []
  }

  var body: some View {
    Group {
      if sentences.isEmpty { placeholder } else { lines }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background { ActiveLine(sentences: sentences, id: $activeID) }
    .overlay(alignment: .bottomTrailing) {
      if detail.hasTranscript { translateButton }
    }
    // Not behind a locked screen, where nobody reads them.
    .task(id: [needsLiveLines, scenePhase != .background]) {
      while scenePhase != .background, !Task.isCancelled {
        playFromFile()
        isStored = TranscriptStore.shared.exists(episodeTitle: episode.title, podcastTitle: episode.podcastTitle)
        if needsLiveLines {
          live.keepWriting(episode, localFile: AudioManager.shared.downloadedFileURL(for: episode))
        } else if AudioManager.shared.downloadedFileURL(for: episode) != nil {
          return
        }
        try? await Task.sleep(for: .seconds(5))
      }
    }
    .sensoryFeedback(.selection, trigger: tappedLine)
    .episodeDetailSheetsAndAlerts(
      viewModel: detail,
      showDeleteConfirmation: .constant(false),
      showSubtitleSettings: .constant(false),
      showRegenerateConfirmation: .constant(false),
      showTranslationLanguagePicker: $showsLanguagePicker)
  }

  /// A stream can play seconds away from the time it gives, and the words with
  /// it. Downloads once per visit, by the rules of automatic downloads, so a
  /// cancelled one stays cancelled.
  private func playFromFile() {
    if AudioManager.shared.isPlaying { AudioManager.shared.switchToDownload() }
    let network = NetworkMonitor.shared
    guard !hasAskedForFile,
      network.isOnWiFiOrEthernet
        || network.isCellular && UserDefaults.standard.bool(forKey: "allowCellularAutoDownload")
    else { return }
    hasAskedForFile = true
    DownloadManager.shared.downloadEpisode(
      episode: detail.episode, podcastTitle: episode.podcastTitle,
      language: LiveTranscriber.language(of: episode), requestedByUser: false)
  }

  // MARK: - Lines

  private var lines: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 20) {
          ForEach(sentences) { sentence in
            line(sentence, isActive: sentence.id == activeID).id(sentence.id)
          }
          if needsLiveLines, let problem {
            Label(problem, systemImage: "exclamationmark.triangle")
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 24)
      }
      .scrollIndicators(.hidden)
      .mask {
        LinearGradient(
          stops: [
            .init(color: .clear, location: 0), .init(color: .black, location: 0.06),
            .init(color: .black, location: 0.88), .init(color: .clear, location: 1),
          ], startPoint: .top, endPoint: .bottom)
      }
      .onScrollPhaseChange { _, phase, context in
        if phase == .interacting { isFollowing = false }
        isScrolling = !isFollowing && phase != .idle
        dragStart = phase == .interacting ? context.geometry.contentOffset.y : nil
        wasDragged = false
      }
      .onScrollGeometryChange(for: Bool.self) { geometry in
        dragStart.map { abs(geometry.contentOffset.y - $0) > 20 } ?? false
      } action: { _, isFar in
        wasDragged = isFar
      }
      // Reading elsewhere ends by itself, as it does with lyrics, once the
      // list has been still for a while.
      .task(id: [isFollowing, isScrolling]) {
        guard !isFollowing, !isScrolling, (try? await Task.sleep(for: .seconds(6))) != nil else { return }
        isFollowing = true
      }
      // VoiceOver moves through the lines by itself.
      .onChange(of: isFollowing && !isVoiceOverOn ? activeID : nil, initial: true) { _, id in
        guard let id else { return }
        defer { hasLanded = true }
        withAnimation(reduceMotion || !hasLanded ? nil : .smooth(duration: 0.45)) {
          // Centered across: x 0 pulls the line to the edge, past its margin, and
          // it swings back.
          proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.25))
        }
      }
    }
  }

  private func line(_ sentence: TranscriptSentence, isActive: Bool) -> some View {
    let showsTranslation = detail.translation.effectiveDisplayMode != .originalOnly
    return VStack(alignment: .leading, spacing: 10) {
      Button {
        // A slow drag ends as a tap on the line under the finger. A finger that
        // slips a little is still one.
        guard !wasDragged else { return }
        tappedLine += 1
        isFollowing = true
        activeID = sentence.id
        detail.audioManager.seek(to: sentence.startTime)
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text(sentence.isMusicMarker ? "♪" : sentence.text)
            .font(.title2.bold())
          if showsTranslation, let translation = sentence.translatedText {
            Text(translation).font(.body.weight(.medium))
          }
        }
        .foregroundStyle(isActive ? .primary : .secondary)
        .opacity(isActive ? 1 : 0.8)
        .animation(.smooth(duration: 0.3), value: isActive)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
      }
      .buttonStyle(LineButtonStyle())
      .accessibilityAddTraits(isActive ? .isSelected : [])
      .accessibilityHint("Plays from here")

      ForEach(songs.filter { $0.time.map { sentence.startTime..<songsEnd(after: sentence) ~= $0 } ?? false }) { song in
        Link(destination: song.url) {
          Label("\(song.title) · \(song.artist)", systemImage: "music.note")
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(.pink.opacity(0.18), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Apple Music")
      }
    }
  }

  /// At most 30 seconds on: after a live line, the rest of the episode can be missing.
  private func songsEnd(after sentence: TranscriptSentence) -> TimeInterval {
    let next = sentences.first { $0.startTime > sentence.startTime }?.startTime ?? .infinity
    return min(next, sentence.endTime + 30)
  }

  private var problem: LocalizedStringKey? {
    switch live.status {
    case .failed: "The words couldn't be written for this part. Trying again…"
    case .noLanguageModel: "The show's language couldn't be loaded. Check your connection."
    case .needsWiFi: "Writing from here needs a large download. Connect to Wi-Fi, or download the episode."
    case .listening, .downloadingModel, .notAllowed: nil
    }
  }

  // MARK: - Before the first line

  @ViewBuilder
  private var placeholder: some View {
    switch live.status {
    case .failed where needsLiveLines, .noLanguageModel where needsLiveLines, .needsWiFi where needsLiveLines:
      ContentUnavailableView(
        "No Transcript", systemImage: "captions.bubble", description: problem.map { Text($0) })
    case .notAllowed where needsLiveLines:
      ContentUnavailableView {
        Label("No Transcript", systemImage: "captions.bubble")
      } description: {
        Text(verbatim: TranscriptManager.speechDeniedError)
      } actions: {
        #if os(iOS)
        if let settings = URL(string: UIApplication.openSettingsURLString) {
          Link("Open Settings", destination: settings)
        }
        #endif
      }
    case .downloadingModel(let progress) where needsLiveLines:
      VStack(spacing: 12) {
        ProgressView(value: progress).frame(maxWidth: 200)
        Text("Getting this language ready. Only needed once.")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    default:
      VStack(spacing: 12) {
        ProgressView()
        Text(detail.audioManager.isPlaying ? "Listening…" : "Play to see the words")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
  }

  private var translateButton: some View {
    Button("Translate", systemImage: "translate") { showsLanguagePicker = true }
      .labelStyle(.iconOnly)
      .font(.body.weight(.semibold))
      .foregroundStyle(.primary)
      .frame(width: 44, height: 44)
      .glassEffect(.regular.interactive(), in: .circle)
      .padding(.trailing, 24)
      .padding(.bottom, 8)
  }
}

/// Follows the clock on its own, so its ticks don't redraw the list.
private struct ActiveLine: View {
  let sentences: [TranscriptSentence]
  @Binding var id: Int?

  var body: some View {
    Color.clear
      .onChange(
        of: sentences.activeID(at: AudioManager.shared.currentTime, pastEndGrace: .infinity), initial: true
      ) { id = $1 }
  }
}

/// The line lighting up answers the tap. Dimming it first, as the plain style
/// does, reads as a flicker.
private struct LineButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label }
}
