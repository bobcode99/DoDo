//
//  AISettingsLocalServerSection.swift
//  PodcastAnalyzer
//
//  Local server (LM Studio / Ollama) configuration section of AISettingsView.
//

import SwiftUI

struct AISettingsLocalServerSection: View {
    let modelState: AIModelFetchState

    @Bindable private var settings = AISettingsManager.shared

    @State private var lmstudioURLText: String = ""
    @State private var ollamaURLText: String = ""

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text("No API key needed!")
                        .font(.subheadline)
                        .fontWeight(.medium)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }

                Text("Runs locally on your machine. Make sure \(settings.selectedProvider.displayName) is running before connecting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Base URL configuration
            LabeledContent("Server URL") {
                TextField("http://localhost:1234", text: localURLBinding)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
            }

            // Optional Bearer token — LM Studio 0.4.0+ supports an
            // optional auth toggle under Server Settings > Manage Tokens.
            // Leave blank if the server doesn't require it.
            if settings.selectedProvider == .lmstudio {
                AIAPIKeyField(provider: .lmstudio, modelState: modelState)
                    .help("Optional. Create one in LM Studio › Developer › Server Settings › Manage Tokens.")
            }

            // Model selection with refresh button
            HStack {
                AIModelPicker(provider: settings.selectedProvider, modelState: modelState)

                AIModelRefreshButton(provider: settings.selectedProvider, modelState: modelState)
            }

            AIModelFetchStatusView(provider: settings.selectedProvider, modelState: modelState)

            Toggle(isOn: $settings.disableThinkingForLocalModels) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Disable Thinking")
                    // Describes the behaviour rather than naming a model. The
                    // old copy recommended this "for DeepSeek-R1", which dates
                    // the setting to January 2025 and says nothing useful to
                    // anyone running a reasoning model released since.
                    Text("Asks the server to skip thinking, so reasoning models answer directly. No effect on models without a thinking mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            AITestConnectionButton(modelState: modelState)
        } header: {
            Text("\(settings.selectedProvider.displayName) Configuration")
        } footer: {
            if settings.selectedProvider == .lmstudio {
                Text("Default: http://localhost:1234 — Load a model in LM Studio first, then tap refresh.")
            } else {
                Text("Default: http://localhost:11434 — Run 'ollama serve' and pull a model first.")
            }
        }
        .onAppear {
            lmstudioURLText = settings.lmstudioBaseURL.absoluteString
            ollamaURLText = settings.ollamaBaseURL.absoluteString
        }
    }

    /// Binding for the local server URL text field (LMStudio or Ollama)
    private var localURLBinding: Binding<String> {
        switch settings.selectedProvider {
        case .lmstudio:
            return Binding(
                get: { lmstudioURLText },
                set: { newValue in
                    lmstudioURLText = newValue
                    if let url = URL(string: newValue), !newValue.isEmpty {
                        settings.lmstudioBaseURL = url
                    }
                }
            )
        case .ollama:
            return Binding(
                get: { ollamaURLText },
                set: { newValue in
                    ollamaURLText = newValue
                    if let url = URL(string: newValue), !newValue.isEmpty {
                        settings.ollamaBaseURL = url
                    }
                }
            )
        default:
            return .constant("")
        }
    }
}
