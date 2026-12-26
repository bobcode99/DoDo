//
//  QuestionAskingTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Asking about an episode")
struct QuestionAskingTests {
  private final class Transcript: AIAnalysisTranscriptSource {
    let transcriptText = "words"
    let transcriptSegments: [TranscriptSegment] = []
    let hasTranscript = true
  }

  private struct Refused: Error {}

  @Test func failedQuestionComesBackAndASecondOneIsNotSentMeanwhile() async {
    var asked: [String] = []
    let transcript = Transcript()
    let coordinator = AIAnalysisCoordinator(
      episode: PodcastEpisodeInfo(title: "E", audioURL: "https://example.com/e.mp3"),
      podcastTitle: "P", podcastLanguage: "en",
      isProviderConfigured: { true },
      ask: { question, _, _, _ in
        asked.append(question)
        throw Refused()
      })
    coordinator.attach(transcriptSource: transcript)

    coordinator.askCloudQuestion("first")
    coordinator.askCloudQuestion("second")
    #expect(coordinator.pendingQuestion == "first")

    while coordinator.pendingQuestion != nil { await Task.yield() }
    #expect(asked == ["first"])
    #expect(coordinator.returnedQuestion == "first")

    coordinator.askCloudQuestion("third")
    coordinator.stopCloudQuestion()
    #expect(coordinator.pendingQuestion == nil)
    #expect(coordinator.returnedQuestion == "third")
    #expect(coordinator.cloudQuestionState == .idle)
  }
}
