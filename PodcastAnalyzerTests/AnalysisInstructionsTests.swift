//
//  AnalysisInstructionsTests.swift
//  PodcastAnalyzerTests
//
//  The listener's custom instructions from AI Settings reach every analysis
//  prompt, while DoDo's output format stays in place so results still parse.
//

import Foundation
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Custom analysis instructions")
struct AnalysisInstructionsTests {

    private func systemPrompt(instructions: String, plainText: Bool = false) -> String {
        let settings = AISettingsManager.shared
        let saved = settings.analysisInstructions
        defer { settings.analysisInstructions = saved }
        settings.analysisInstructions = instructions
        return CloudAIService.shared.buildPrompt(
            type: .analysis, transcript: "Hello", episodeTitle: "Ep", podcastTitle: "Show",
            plainText: plainText
        ).system
    }

    @Test("Instructions are added to the analysis prompt, and the JSON format stays")
    func instructionsReachThePrompt() {
        let prompt = systemPrompt(instructions: "Focus on the risks the hosts mention.")
        #expect(prompt.contains("Focus on the risks the hosts mention."))
        #expect(prompt.contains("Return ONLY valid JSON"))
    }

    @Test("The copyable plain-text prompt carries them too")
    func instructionsReachPlainText() {
        #expect(systemPrompt(instructions: "Keep it short.", plainText: true).contains("Keep it short."))
    }

    @Test("The model is told the transcript is speech recognition and may be wrong")
    func warnsAboutRecognitionErrors() {
        #expect(systemPrompt(instructions: "").contains("automatic speech recognition and may contain errors"))
    }

    @Test("Blank instructions add nothing")
    func blankAddsNothing() {
        #expect(!systemPrompt(instructions: "   \n").contains("Listener's instructions"))
    }
}
