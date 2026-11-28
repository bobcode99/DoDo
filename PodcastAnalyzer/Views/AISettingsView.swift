//
//  AISettingsView.swift
//  PodcastAnalyzer
//
//  Settings UI for configuring Cloud AI providers (BYOK)
//

import SwiftUI

struct AISettingsView: View {
    @Bindable private var settings = AISettingsManager.shared
    @State private var modelState = AIModelFetchState()

    var body: some View {
        #if os(macOS)
        macOSBody
        #else
        iOSBody
        #endif
    }

    // MARK: - macOS Body
    #if os(macOS)
    private var macOSBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                formContent
            }
            .padding(20)
            .frame(maxWidth: 600, alignment: .leading)
        }
        .frame(minWidth: 500, minHeight: 400)
        .navigationTitle("AI Settings")
        .alert(modelState.testResult?.succeeded == true ? "Success" : "Error", item: $modelState.testResult) { _ in
            Button("OK", role: .cancel) {}
        } message: { result in
            Text(result.message)
        }
        .onAppear { modelState.autoFetchIfNeeded(for: settings.selectedProvider) }
        .onDisappear { modelState.cancelProbes() }
    }
    #endif

    // MARK: - iOS Body
    private var iOSBody: some View {
        Form {
            formContent
        }
        .formStyle(.grouped)
        .navigationTitle("AI Settings")
        .alert(modelState.testResult?.succeeded == true ? "Success" : "Error", item: $modelState.testResult) { _ in
            Button("OK", role: .cancel) {}
        } message: { result in
            Text(result.message)
        }
        .onAppear { modelState.autoFetchIfNeeded(for: settings.selectedProvider) }
        .onDisappear { modelState.cancelProbes() }
    }

    // MARK: - Shared Form Content
    @ViewBuilder
    private var formContent: some View {
        AISettingsProviderSection(modelState: modelState)

        if settings.selectedProvider.requiresAPIKey {
            AISettingsAPIKeySection(modelState: modelState)
        }

        if settings.selectedProvider.usesLocalServer {
            AISettingsLocalServerSection(modelState: modelState)
        }

        if settings.selectedProvider == .applePCC {
            AISettingsShortcutsSections()
        }

        AISettingsLanguageSection()
        AISettingsInstructionsSection()
        AISettingsOtherProvidersSection(modelState: modelState)
    }
}

#Preview {
    #if os(macOS)
    AISettingsView()
        .frame(width: 600, height: 500).environment(\.locale, Locale(identifier: "zh-Hant"))
    #else
    NavigationStack {
        AISettingsView()
//            .environment(\.locale , Locale(identifier: "zh-Hant"))
    }
    #endif
}
