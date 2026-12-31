//
//  AdvancedSettingsScreen.swift
//  PodcastAnalyzer
//
//  Power-user settings: speech engine selection (Apple Speech, Whisper, Yap),
//  per-show vocabulary, music detection, audio splitting, and AI providers.
//

import SwiftUI

struct AdvancedSettingsScreen: View {
  @Bindable var viewModel: SettingsViewModel
  @Bindable private var subtitleSettings = SubtitleSettingsManager.shared

  var body: some View {
    List {
      Section {
        Picker("Engine", selection: Binding(
          get: { viewModel.selectedTranscriptEngine },
          set: { viewModel.setTranscriptEngine($0) }
        )) {
          ForEach(TranscriptEngine.allCases) { engine in
            Text(engine.displayName).tag(engine)
          }
        }
      } header: {
        Text("Speech Engine")
      } footer: {
        switch viewModel.selectedTranscriptEngine {
        case .whisper:
          Text("Whisper models download once and stay on device. Larger models are more accurate and slower.")
        case .yapServer:
          Text("Yap Server is a local HTTP service wrapping Apple Speech. No model download required.")
        case .appleSpeech:
          Text("Each podcast uses the language from its RSS feed; download the model for the languages you listen to.")
        }
      }

      if viewModel.selectedTranscriptEngine == .whisper {
        WhisperModelsSection()
      }

      if viewModel.selectedTranscriptEngine == .yapServer {
        YapServerSection()
      }

      Section {
        NavigationLink("Names & Jargon", value: SettingsRoute.transcriptContext)
      } footer: {
        Text("Names & jargon per podcast bias recognition toward each show's vocabulary, and feed the same terms to AI analysis.")
      }

      Section {
        Toggle("Detect Music", isOn: $subtitleSettings.enableMusicDetection)

        if subtitleSettings.enableMusicDetection {
          Picker("Music Sensitivity", selection: $subtitleSettings.musicDetectionSensitivity) {
            ForEach(MusicDetectionSensitivity.allCases, id: \.self) { level in
              Text(level.displayName).tag(level)
            }
          }
        }

        Toggle("Split Long Audio", isOn: $subtitleSettings.splitLongAudio)
      } header: {
        Text("Audio Processing")
      } footer: {
        Text("Lines inside music are kept and marked ♪; hide them in a transcript's subtitle settings. Lower sensitivity catches fainter music. Splitting transcribes in parallel parts, which is faster than a single pass.")
      }

      Section {
        NavigationLink(value: SettingsRoute.aiAnalysis) {
          SettingsRowLabel(
            title: "AI Analysis",
            systemImage: "sparkles",
            tint: .purple,
            value: AISettingsManager.shared.hasConfiguredProvider
              ? Text(verbatim: AISettingsManager.shared.selectedProvider.displayName)
              : Text("Not set up"),
            valueTint: AISettingsManager.shared.hasConfiguredProvider ? .secondary : .orange
          )
        }
      } footer: {
        Text("Configure Apple Shortcuts, your own cloud API keys, or a local LLM server for episode summaries and Q&A.")
      }
    }
    .navigationTitle("Advanced")
    .platformToolbarTitleDisplayMode()
    .onAppear {
      WhisperModelManager.shared.checkAllModelStatuses()
    }
  }
}
