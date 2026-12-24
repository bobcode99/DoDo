//
//  AnalysisOptionsView.swift
//  PodcastAnalyzer
//
//  What can be adjusted before a run: the shortcut to use and the show format.
//

import SwiftUI

struct AnalysisOptionsView: View {
  let viewModel: EpisodeDetailViewModel
  @Bindable var uiState: AIAnalysisUIState
  @FocusState private var isFormatFieldFocused: Bool
  @Bindable private var shortcuts = ShortcutsAIService.shared

  private let settings = AISettingsManager.shared

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      // Quick switch, only when the Shortcuts provider has a choice to make.
      if settings.selectedProvider == .applePCC, shortcuts.shortcutNames.count > 1 {
        Picker("Shortcut", selection: $shortcuts.shortcutName) {
          ForEach(shortcuts.shortcutNames, id: \.self) { Text($0).tag($0) }
        }
        .pickerStyle(.menu)
      }

      formatHintField
    }
  }

  private var formatHintField: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Label("Show Format (optional)", systemImage: "text.alignleft")
          .font(.caption)
          .fontWeight(.semibold)
          .foregroundStyle(.secondary)
        Spacer()
        if uiState.formatHint != nil {
          Button("Save as default") {
            settings.saveFormatHint(uiState.formatHintDraft, for: viewModel.podcastTitle)
            uiState.formatHintSaved = true
            Task {
              try? await Task.sleep(for: .seconds(1.5))
              uiState.formatHintSaved = false
            }
          }
          .font(.caption)
          .foregroundStyle(uiState.formatHintSaved ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
          #if os(macOS)
          .buttonStyle(.plain)
          #endif
        }
      }

      HStack(alignment: .top, spacing: 0) {
        TextField(
          "e.g. Starts with sponsor, then market news, guest interview, listener Q&A, closing",
          text: $uiState.formatHintDraft,
          axis: .vertical
        )
        .font(.caption)
        .lineLimit(2...4)
        .textFieldStyle(.plain)
        .focused($isFormatFieldFocused)

        // Dismiss keyboard button — only visible while the field is focused
        if isFormatFieldFocused {
          Button {
            isFormatFieldFocused = false
          } label: {
            Label("Dismiss", systemImage: "keyboard.chevron.compact.down")
              .labelStyle(.iconOnly)
              .font(.caption)
              .foregroundStyle(.secondary)
              .padding(4)
          }
          #if os(macOS)
          .buttonStyle(.plain)
          #endif
        }
      }
      .padding(10)
      .background(Color.platformSystemGray6)
      .clipShape(.rect(cornerRadius: 8))
      .overlay(
        RoundedRectangle(cornerRadius: 8)
          .strokeBorder(isFormatFieldFocused ? AnyShapeStyle(.tint.opacity(0.5)) : AnyShapeStyle(Color.clear), lineWidth: 1)
      )

      // Set in AI Settings, so say so here, or a changed result has no visible cause.
      if !settings.analysisInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Label("Using your custom instructions from AI Settings", systemImage: "text.badge.star")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
  }
}
