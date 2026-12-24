//
//  AIAnalysisSetupView.swift
//  PodcastAnalyzer
//
//  What stands in for the AI page, or one of its tabs, while a run is not
//  possible: the one missing step, and the button that does it.
//

import SwiftUI

/// Whether an analysis can run, and if not, what to do first.
enum AIAnalysisReadiness: Equatable {
  case needsProvider
  case needsTranscript
  case ready

  /// A saved result is worth showing without a provider or a transcript.
  init(hasProvider: Bool, hasTranscript: Bool, hasSavedResult: Bool) {
    if hasSavedResult || (hasProvider && hasTranscript) {
      self = .ready
    } else if hasProvider {
      self = .needsTranscript
    } else {
      self = .needsProvider
    }
  }
}

extension EpisodeDetailViewModel {
  func aiReadiness(hasSavedResult: Bool) -> AIAnalysisReadiness {
    AIAnalysisReadiness(
      hasProvider: AISettingsManager.shared.hasConfiguredProvider,
      // A stored transcript loads a moment after the page opens; without the
      // store check the page would first ask to generate one.
      hasTranscript: hasTranscript
        || TranscriptStore.shared.exists(episodeTitle: episode.title, podcastTitle: podcastTitle),
      hasSavedResult: hasSavedResult
    )
  }
}

struct AIAnalysisSetupView: View {
  let readiness: AIAnalysisReadiness
  let viewModel: EpisodeDetailViewModel
  let uiState: AIAnalysisUIState

  var body: some View {
    VStack(spacing: 16) {
      switch readiness {
      case .needsProvider:
        ContentUnavailableView {
          Label("AI Isn't Set Up", systemImage: "sparkles")
        } description: {
          Text("Choose an AI provider to get summaries and ask questions about this episode.")
        } actions: {
          Button("Set Up AI") { uiState.showSettingsSheet = true }
            .buttonStyle(.accentProminent)
        }
      case .needsTranscript:
        let isTranscribing = viewModel.transcript.isTranscriptProcessing
        ContentUnavailableView {
          Label(isTranscribing ? "Transcribing…" : "No Transcript Yet", systemImage: "captions.bubble")
        } description: {
          Text(isTranscribing
            ? "You can analyze this episode when the transcript is ready."
            : "AI analysis reads the episode's transcript.")
        } actions: {
          NavigationLink(isTranscribing ? "View Transcript" : "Generate Transcript", value: transcriptRoute)
            .buttonStyle(.accentProminent)
        }
      case .ready:
        EmptyView()
      }

      if viewModel.hasTranscript {
        CopyAnalysisPromptButton(uiState: uiState)
      }
    }
  }

  private var transcriptRoute: EpisodeTranscriptRoute {
    EpisodeTranscriptRoute(
      episode: viewModel.episode,
      podcastTitle: viewModel.podcastTitle,
      fallbackImageURL: viewModel.imageURLString,
      podcastLanguage: viewModel.podcastLanguage
    )
  }
}

/// Opens the prompt preview. It needs no provider: the point is to paste the
/// prompt into another app.
struct CopyAnalysisPromptButton: View {
  let uiState: AIAnalysisUIState

  var body: some View {
    Button {
      uiState.showPromptPreview = true
    } label: {
      HStack(spacing: 6) {
        Image(systemName: uiState.promptCopied ? "checkmark.circle.fill" : "doc.on.doc")
          .accessibilityHidden(true)
        Text(uiState.promptCopied ? "Copied — paste into your LLM" : "Copy prompt for external LLM")
      }
      .font(.subheadline)
      .foregroundStyle(uiState.promptCopied ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
      .frame(maxWidth: .infinity, minHeight: 44)
      .background(uiState.promptCopied ? AnyShapeStyle(Color.green.opacity(0.1)) : AnyShapeStyle(.tint.opacity(0.1)))
      .clipShape(.rect(cornerRadius: 12))
    }
    .buttonStyle(.plain)
  }
}
