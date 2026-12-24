//
//  AnalysisTabView.swift
//  PodcastAnalyzer
//
//  "Episode Analysis" tab of EpisodeAIAnalysisView: one-shot summary,
//  entities, highlights, quotes, and takeaways.
//

import SwiftUI

struct AnalysisTabView: View {
  let viewModel: EpisodeDetailViewModel
  @Bindable var uiState: AIAnalysisUIState

  private let settings = AISettingsManager.shared

  private var canAnalyze: Bool {
    settings.hasConfiguredProvider && viewModel.hasTranscript
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      AIAnalysisTabHeader(
        title: "Episode Analysis",
        description: "One-shot analysis with summary, entities, highlights, quotes, and takeaways"
      )

      if viewModel.aiAnalysis.isStreaming && viewModel.aiAnalysis.currentStreamingType == .analysis {
        AnalysisProgressCard(
          title: viewModel.aiAnalysis.cloudAnalysisState.analysisMessage
            ?? String.appLocalized("Generating..."),
          startedAt: viewModel.aiAnalysis.analysisStartedAt,
          characterCount: viewModel.aiAnalysis.receivedCharacterCount,
          stop: viewModel.aiAnalysis.cancelCloudAnalysis
        )

      } else if case .error(let errorMsg) = viewModel.aiAnalysis.cloudAnalysisState,
                let result = viewModel.aiAnalysis.cloudAnalysisCache.analysis {
        // Regeneration failed — show inline warning + keep old result
        HStack(alignment: .top, spacing: 10) {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .font(.subheadline)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 3) {
            Text("Analysis failed — showing previous result")
              .font(.caption)
              .fontWeight(.semibold)
              .foregroundStyle(.orange)
            Text(errorMsg)
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
          Spacer()
        }
        .padding(10)
        .background(Color.orange.opacity(0.1))
        .clipShape(.rect(cornerRadius: 8))

        AnalysisResultCardView(result: result, viewModel: viewModel)

      } else if let result = viewModel.aiAnalysis.cloudAnalysisCache.analysis {
        // Normal completed state
        AnalysisResultCardView(result: result, viewModel: viewModel)

      } else {
        // Show analysis error prominently at the top so it's not missed
        if case .error(let errorMsg) = viewModel.aiAnalysis.cloudAnalysisState {
          analysisErrorBanner(message: errorMsg, isRetry: viewModel.aiAnalysis.cloudAnalysisCache.analysis == nil)
        }

        // Finished with nothing to show: name it, instead of silently
        // resetting to the Analyze button as if the run never happened.
        if case .completed = viewModel.aiAnalysis.cloudAnalysisState {
          emptyResponseBanner
        }

        // No result yet — show hint field + analyze button
        AnalysisOptionsView(viewModel: viewModel, uiState: uiState)

        generateButton(
          title: "Analyze Episode",
          action: {
            viewModel.aiAnalysis.generateCloudAnalysis(type: .analysis, formatHint: uiState.formatHint)
          }
        )
      }
    }
  }

  /// Pair of buttons shown together: primary "Analyze" + secondary "Copy prompt".
  /// Stacked so the secondary action is discoverable instead of buried behind a long-press.
  private func generateButton(title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
    VStack(spacing: 10) {
      Button(action: action) {
        HStack {
          Image(systemName: "sparkles")
            .accessibilityHidden(true)
          Text(title)
        }
        .frame(maxWidth: .infinity)
        .padding()
        .accentFilled(in: .rect(cornerRadius: 12))
        .opacity(canAnalyze ? 1 : 0.4)
      }
      .disabled(!canAnalyze)

      if viewModel.hasTranscript {
        copyPromptLink
      }
    }
  }

  /// Visible secondary action: opens the prompt preview sheet. Independent of
  /// `canAnalyze` (a configured provider isn't required) — the entire purpose is
  /// to let users paste the prompt into their own external LLM.
  private var copyPromptLink: some View {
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
      .frame(maxWidth: .infinity)
      .padding(.vertical, 10)
      .background(uiState.promptCopied ? AnyShapeStyle(Color.green.opacity(0.1)) : AnyShapeStyle(.tint.opacity(0.1)))
      .clipShape(.rect(cornerRadius: 10))
    }
    .buttonStyle(.plain)
  }

  /// The run finished but produced nothing to persist — rare now that raw
  /// replies are kept, but a silent reset to the Analyze button reads as
  /// "nothing happened", which is the exact confusion this replaces.
  private var emptyResponseBanner: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "questionmark.circle.fill")
        .foregroundStyle(.orange)
        .font(.subheadline)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text("Finished, but the model returned nothing")
          .font(.caption)
          .fontWeight(.semibold)
          .foregroundStyle(.orange)
        Text("Tap Analyze Episode to try again.")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .padding(10)
    .background(Color.orange.opacity(0.1))
    .clipShape(.rect(cornerRadius: 8))
  }

  /// Prominent error banner with optional retry messaging.
  /// `isRetry` = false means there's no previous result, so label as "Analysis failed".
  private func analysisErrorBanner(message: String, isRetry: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: "xmark.circle.fill")
          .foregroundStyle(.red)
          .font(.subheadline)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: 3) {
          Text(isRetry ? "Analysis failed" : "Regeneration failed")
            .font(.subheadline)
            .fontWeight(.semibold)
            .foregroundStyle(.red)

          Text(message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }

        Spacer(minLength: 0)
      }

      Text("Fix the issue above and tap Analyze to retry.")
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }
    .padding(12)
    .background(Color.red.opacity(0.08))
    .clipShape(.rect(cornerRadius: 10))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .strokeBorder(Color.red.opacity(0.2), lineWidth: 1)
    )
  }
}
