//
//  RegenerateAnalysisSheet.swift
//  PodcastAnalyzer
//

import SwiftUI

struct RegenerateAnalysisSheet: View {
  let viewModel: EpisodeDetailViewModel
  let uiState: AIAnalysisUIState
  @Environment(\.dismiss) private var dismiss

  private var canAnalyze: Bool {
    AISettingsManager.shared.hasConfiguredProvider && viewModel.hasTranscript
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        AnalysisOptionsView(viewModel: viewModel, uiState: uiState)
          .padding()
      }
      .navigationTitle("Regenerate")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Run Analysis") {
            viewModel.aiAnalysis.generateCloudAnalysis(type: .analysis, formatHint: uiState.formatHint)
            dismiss()
          }
          .disabled(!canAnalyze)
        }
      }
    }
    .presentationDetents([.medium, .large])
    #if os(macOS)
    .frame(minWidth: 420, minHeight: 260)
    #endif
  }
}
