//
//  EpisodeAIAnalysisView.swift
//  PodcastAnalyzer
//
//  Cloud-based AI analysis view using user-provided API keys (BYOK)
//  Uses CloudAIService for transcript analysis
//

import SwiftUI

/// View for cloud-based AI transcript analysis
struct EpisodeAIAnalysisView: View {
  private var toolbarPlacement: ToolbarItemPlacement {
    #if os(iOS)
    return .topBarTrailing
    #else
    return .primaryAction
    #endif
  }
  @Bindable var viewModel: EpisodeDetailViewModel

  @State private var uiState = AIAnalysisUIState()

  private let settings = AISettingsManager.shared

  private var cloudQuestionIsAnalyzing: Bool {
    if case .analyzing = viewModel.aiAnalysis.cloudQuestionState { return true }
    return false
  }

  private var readiness: AIAnalysisReadiness {
    viewModel.aiReadiness(
      hasSavedResult: viewModel.aiAnalysis.hasAIAnalysis || viewModel.aiAnalysis.isStreaming)
  }

  var body: some View {
    let readiness = readiness
    VStack(spacing: 0) {
      if readiness == .ready {
        Picker("View", selection: $uiState.selectedTab) {
          ForEach(CloudAnalysisTab.allCases) { tab in
            Text(tab.displayName).tag(tab)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal)
        .padding(.vertical, 8)

        Divider()
      }

      ScrollViewReader { proxy in
        ScrollView {
          if readiness == .ready {
            aiContentView
          } else {
            AIAnalysisSetupView(readiness: readiness, viewModel: viewModel, uiState: uiState)
              .padding()
          }
        }
        .onChange(of: viewModel.aiAnalysis.cloudAnalysisCache.questionAnswers.count) { _, _ in
          scrollChatToBottom(proxy: proxy)
        }
        .onChange(of: cloudQuestionIsAnalyzing) { _, isAnalyzing in
          if isAnalyzing { scrollChatToBottom(proxy: proxy) }
        }
      }
    }
    .onAppear {
      uiState.formatHintDraft = settings.formatHint(for: viewModel.podcastTitle)
    }
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      if readiness != .needsProvider {
        ToolbarItem(placement: toolbarPlacement) {
          Button("Settings", systemImage: "gear") {
            uiState.showSettingsSheet = true
          }
          .labelStyle(.iconOnly)
        }
      }
      if uiState.selectedTab == .analysis,
         viewModel.aiAnalysis.cloudAnalysisCache.analysis != nil || viewModel.aiAnalysis.isStreaming {
        ToolbarItem(placement: toolbarPlacement) {
          AnalysisActionsMenu(viewModel: viewModel, uiState: uiState)
        }
      }
    }
    .sheet(isPresented: $uiState.showRegenerateSheet) {
      RegenerateAnalysisSheet(viewModel: viewModel, uiState: uiState)
    }
    .sheet(isPresented: $uiState.showSettingsSheet) {
      NavigationStack {
        AISettingsView()
          #if os(iOS)
          .navigationBarTitleDisplayMode(.inline)
          #endif
          .toolbar {
            ToolbarItem(placement: toolbarPlacement) {
              Button("Done") { uiState.showSettingsSheet = false }
            }
          }
      }
    }
    .sheet(isPresented: $uiState.showPromptPreview) {
      PromptPreviewSheet(
        podcastTitle: viewModel.podcastTitle,
        episodeTitle: viewModel.episode.title,
        podcastLanguage: viewModel.podcastLanguage,
        transcript: viewModel.transcript.transcriptText,
        formatHint: uiState.formatHint,
        onCopied: {
          uiState.promptCopied = true
          Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            uiState.promptCopied = false
          }
        }
      )
    }
  }

  // MARK: - AI Content View (shared between scrolled and non-scrolled modes)

  @ViewBuilder
  private var aiContentView: some View {
    VStack(alignment: .leading, spacing: 16) {
      switch uiState.selectedTab {
      case .analysis:
        AnalysisTabView(viewModel: viewModel, uiState: uiState)
      case .askQuestion:
        QuestionAnswerTabView(viewModel: viewModel, uiState: uiState)
      }
    }
    .padding()
  }

  private func scrollChatToBottom(proxy: ScrollViewProxy) {
    withAnimation(.easeOut(duration: 0.25)) {
      proxy.scrollTo("qa-bottom-anchor", anchor: .bottom)
    }
  }
}
