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
    guard !detail.hasTranscript,
      !TranscriptStore.shared.exists(episodeTitle: episode.title, podcastTitle: episode.podcastTitle)
    else { return false }
    if case .failed = detail.transcript.rssTranscriptState { return true }
    return detail.episode.transcriptURL == nil
  }

  private var sentences: [TranscriptSentence] {
    detail.hasTranscript ? detail.transcript.transcriptSentences : live.sentences
  }

  private var activeID: Int? { sentences.activeID(at: detail.audioManager.currentTime, pastEndGrace: .infinity) }

  private var songs: [EpisodeSong] {
    isMusicOn ? SongFinder.shared.findings(for: episode.id)?.songs ?? [] : []
  }

  var body: some View {
    Group {
      if sentences.isEmpty { placeholder } else { lines }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay(alignment: .bottomTrailing) {
      if detail.hasTranscript { translateButton }
    }
    // Not behind a locked screen, where nobody reads them.
    .task(id: needsLiveLines && scenePhase != .background) {
      while needsLiveLines, scenePhase != .background, !Task.isCancelled {
        live.keepWriting(
          episode, language: detail.podcastLanguage, localFile: detail.localAudioPath.map { URL(filePath: $0) })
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

  // MARK: - Lines

  private var lines: some View {
    let activeID = activeID
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 20) {
          ForEach(sentences) { sentence in
            line(sentence, isActive: sentence.id == activeID).id(sentence.id)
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
      .onScrollPhaseChange { _, phase in
        if phase == .interacting { isFollowing = false }
      }
      // Reading elsewhere ends by itself, as it does with lyrics.
      .task(id: isFollowing) {
        guard !isFollowing, (try? await Task.sleep(for: .seconds(6))) != nil else { return }
        isFollowing = true
      }
      // VoiceOver moves through the lines by itself.
      .onChange(of: isFollowing && !isVoiceOverOn ? activeID : nil, initial: true) { old, id in
        guard let id else { return }
        // Equal only when the list appears.
        withAnimation(reduceMotion || old == id ? nil : .smooth(duration: 0.45)) {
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
        tappedLine += 1
        isFollowing = true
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

      ForEach(songs.filter { $0.time.map { sentence.startTime..<nextStart(after: sentence) ~= $0 } ?? false }) { song in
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

  private func nextStart(after sentence: TranscriptSentence) -> TimeInterval {
    sentences.first { $0.startTime > sentence.startTime }?.startTime ?? .infinity
  }

  // MARK: - Before the first line

  @ViewBuilder
  private var placeholder: some View {
    switch live.status {
    case .failed where needsLiveLines:
      ContentUnavailableView(
        "No Transcript", systemImage: "captions.bubble",
        description: Text("The words couldn't be written for this episode. Try again after downloading it."))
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

/// The line lighting up answers the tap. Dimming it first, as the plain style
/// does, reads as a flicker.
private struct LineButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label }
}
