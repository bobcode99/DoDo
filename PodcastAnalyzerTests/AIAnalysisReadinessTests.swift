//
//  AIAnalysisReadinessTests.swift
//  PodcastAnalyzerTests
//
//  What the AI page shows: the analysis, or the one step missing before it.
//

import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("AI analysis readiness")
struct AIAnalysisReadinessTests {

    private func readiness(provider: Bool, transcript: Bool, saved: Bool = false) -> AIAnalysisReadiness {
        AIAnalysisReadiness(hasProvider: provider, hasTranscript: transcript, hasSavedResult: saved)
    }

    @Test("A run needs both a provider and a transcript")
    func readyWithBoth() {
        #expect(readiness(provider: true, transcript: true) == .ready)
        #expect(readiness(provider: false, transcript: true) == .needsProvider)
        #expect(readiness(provider: true, transcript: false) == .needsTranscript)
    }

    @Test("With both missing, only the provider is asked for")
    func neitherAsksForProviderFirst() {
        #expect(readiness(provider: false, transcript: false) == .needsProvider)
    }

    @Test("A saved result shows whatever is missing")
    func savedResultAlwaysShows() {
        #expect(readiness(provider: false, transcript: true, saved: true) == .ready)
        #expect(readiness(provider: false, transcript: false, saved: true) == .ready)
        #expect(readiness(provider: true, transcript: false, saved: true) == .ready)
    }
}
