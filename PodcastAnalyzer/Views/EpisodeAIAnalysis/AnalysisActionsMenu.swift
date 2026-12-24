//
//  AnalysisActionsMenu.swift
//  PodcastAnalyzer
//
//  Toolbar actions for the episode's analysis, reachable without scrolling to
//  the end of a long result.
//

import SwiftUI

struct AnalysisActionsMenu: View {
  let viewModel: EpisodeDetailViewModel
  let uiState: AIAnalysisUIState

  var body: some View {
    Menu("More", systemImage: "ellipsis.circle") {
      if let parsed = viewModel.aiAnalysis.cloudAnalysisCache.analysis?.parsedAnalysis {
        Button("Share", systemImage: "square.and.arrow.up") {
          let text = parsed.formatAsShareableText(
            episodeTitle: viewModel.episode.title,
            podcastTitle: viewModel.podcastTitle
          )
          PlatformShareSheet.share(items: [text])
        }
      }
      if viewModel.aiAnalysis.cloudAnalysisCache.analysis != nil {
        Button("Regenerate", systemImage: "arrow.clockwise") {
          uiState.showRegenerateSheet = true
        }
        .disabled(
          viewModel.aiAnalysis.isStreaming || viewModel.aiReadiness(hasSavedResult: false) != .ready)
      }
      if viewModel.hasTranscript {
        Button("Copy Prompt", systemImage: "doc.on.doc") {
          uiState.showPromptPreview = true
        }
      }
    }
  }
}
