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

  var body: some View {
    VStack(spacing: 0) {
      // Configuration banner
      configurationBanner

      // Tab selection
      ScrollView(.horizontal) {
        HStack(spacing: 12) {
          ForEach(CloudAnalysisTab.allCases) { tab in
            tabButton(for: tab)
          }
        }
        .padding(.horizontal)
        .padding(.vertical, 4)
      }
      .scrollIndicators(.hidden)

      Divider()

      ScrollViewReader { proxy in
        ScrollView {
          aiContentView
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
      ToolbarItem(placement: toolbarPlacement) {
        Button("AI Settings", systemImage: "gear") {
          uiState.showSettingsSheet = true
        }
        .labelStyle(.iconOnly)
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

  // MARK: - Configuration Banner

  @ViewBuilder
  private var configurationBanner: some View {
    if !settings.hasConfiguredProvider {
      // No API key configured
      HStack {
        Image(systemName: "key.fill")
          .foregroundStyle(.orange)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: 2) {
          Text("API Key Required")
            .font(.subheadline)
            .fontWeight(.medium)
          Text("Configure your cloud AI provider to analyze transcripts")
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        Spacer()

        Button("Setup") {
          uiState.showSettingsSheet = true
        }
        .buttonStyle(.accentProminent)
        .controlSize(.small)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .frame(minHeight: 60)
      .background(Color.orange.opacity(0.1))
    } else if !viewModel.hasTranscript {
      // No transcript available
      HStack {
        Image(systemName: "doc.text")
          .foregroundStyle(.tint)
          .accessibilityHidden(true)

        Text("Generate a transcript first to enable AI analysis")
          .font(.caption)
          .foregroundStyle(.secondary)

        Spacer()
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .frame(minHeight: 60)
      .background(.tint.opacity(0.1))
    }
  }

  // MARK: - Tab Button

  private func tabButton(for tab: CloudAnalysisTab) -> some View {
    let isSelected = uiState.selectedTab == tab
    return Button {
      uiState.selectedTab = tab
    } label: {
      let label = HStack(spacing: 6) {
        Image(systemName: tab.icon)
          .imageScale(.small)
        Text(tab.displayName)
      }
      .font(.subheadline)
      .padding(.horizontal, 12)
      .padding(.vertical, 8)

      // The selected pill fills with the accent, so its label colour has to be
      // derived from that fill rather than assumed white — the shipped default
      // accent is white in dark mode, which made the selected tab unreadable.
      Group {
        if isSelected {
          label.accentFilled(in: .rect(cornerRadius: 8))
        } else {
          label.foregroundStyle(.primary)
        }
      }
      // Pads the hit area out to 44pt without growing the drawn pill.
      .padding(.vertical, 4)
      .contentShape(.rect)
    }
    #if os(macOS)
    .buttonStyle(.plain)      // 🔑 THIS fixes the weird macOS behavior
    #endif
  }

  private func scrollChatToBottom(proxy: ScrollViewProxy) {
    withAnimation(.easeOut(duration: 0.25)) {
      proxy.scrollTo("qa-bottom-anchor", anchor: .bottom)
    }
  }
}
