//
//  AISettingsInstructionsSection.swift
//  PodcastAnalyzer
//
//  The listener's own instructions for episode analysis: what to focus on and
//  how to write it. DoDo keeps the output format, so results still display.
//

import SwiftUI

struct AISettingsInstructionsSection: View {
    @Bindable private var settings = AISettingsManager.shared

    var body: some View {
        Section {
            TextField(
                "e.g. Focus on investment ideas and the risks the hosts mention. Keep takeaways short.",
                text: $settings.analysisInstructions,
                axis: .vertical
            )
            .lineLimit(3...8)

            if !settings.analysisInstructions.isEmpty {
                Button("Clear Instructions", role: .destructive) {
                    settings.analysisInstructions = ""
                }
            }
        } header: {
            Text("Custom Instructions")
        } footer: {
            Text("Added to every episode analysis, like a note to the AI. DoDo still sets the answer's format, so results keep displaying.")
        }
    }
}
