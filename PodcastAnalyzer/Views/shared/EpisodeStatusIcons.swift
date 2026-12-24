//
//  EpisodeStatusIcons.swift
//  PodcastAnalyzer
//
//  Created by Bob on 2026/1/4.
//

import SwiftUI

/// The strip of small status icons for an episode: on rows, on Up Next covers
/// and on the episode page. Icons take the font around them.
///
/// Reads the running transcript job itself, so its progress redraws this strip
/// and not the row it sits in.
struct EpisodeStatusIcons: View {
  let episodeKey: String
  let isStarred: Bool
  let downloadState: DownloadState
  let hasTranscript: Bool
  let hasAIAnalysis: Bool
  var isCompleted = false
  var isTranslating = false
  /// Backs the strip with a material so it reads on top of a cover.
  var onArtwork = false

  @ScaledMetric(relativeTo: .caption2) private var ringSize: CGFloat = 14
  /// `hasTranscript` is what the parent read earlier; a job that finished since
  /// wins over it.
  @State private var transcriptJustFinished = false

  private var transcriptStatus: TranscriptJobStatus? {
    TranscriptManager.shared.activeJobs[episodeKey]?.status
  }

  private var transcriptProgress: Double? {
    switch transcriptStatus {
    case .downloadingModel(let progress), .transcribing(let progress): progress
    case .queued, .waitingForDownload: 0
    case .completed, .failed, nil: nil
    }
  }

  var body: some View {
    let transcriptProgress = transcriptProgress
    let showsTranscript = hasTranscript || transcriptJustFinished
    let isEmpty = !isStarred && !showsDownload && transcriptProgress == nil && !showsTranscript
      && !isTranslating && !hasAIAnalysis && !isCompleted

    HStack(spacing: 4) {
      if isStarred {
        icon("star.fill", "Starred", .yellow)
      }

      downloadIcon

      if let transcriptProgress {
        DownloadProgressRing(
          progress: transcriptProgress, size: ringSize, color: .purple, symbol: "captions.bubble.fill"
        )
        .accessibilityLabel("Transcribing")
      } else if showsTranscript {
        icon("captions.bubble.fill", "Transcript", .purple)
      }

      if isTranslating {
        Image(systemName: "translate")
          .foregroundStyle(.tint)
          .symbolEffect(.pulse)
          .accessibilityLabel("Translating in progress")
      }

      if hasAIAnalysis {
        icon("sparkles", "AI Analysis", .orange)
      }

      if isCompleted {
        icon("checkmark.circle.fill", "Played", .green)
      }
    }
    .padding(onArtwork && !isEmpty ? 4 : 0)
    .background {
      if onArtwork && !isEmpty {
        RoundedRectangle(cornerRadius: 6).fill(.ultraThinMaterial)
      }
    }
    .onChange(of: transcriptStatus) { _, status in
      if status == .completed { transcriptJustFinished = true }
    }
  }

  private var showsDownload: Bool {
    switch downloadState {
    case .downloading, .finishing, .downloaded: true
    case .notDownloaded, .failed: false
    }
  }

  @ViewBuilder
  private var downloadIcon: some View {
    switch downloadState {
    case .downloading:
      LiveDownloadProgressRing(episodeKey: episodeKey, size: ringSize, symbol: "arrow.down")
    case .finishing:
      ProgressView()
        .controlSize(.mini)
        .accessibilityLabel("Saving")
    case .downloaded:
      icon("arrow.down.circle.fill", "Downloaded", .green)
    case .notDownloaded, .failed:
      EmptyView()
    }
  }

  private func icon(_ name: String, _ label: LocalizedStringKey, _ color: Color) -> some View {
    Image(systemName: name)
      .foregroundStyle(color)
      .accessibilityLabel(label)
  }
}
