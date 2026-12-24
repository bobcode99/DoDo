//
//  CloudAnalysisJobSaveTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@Suite(.serialized)
@MainActor
struct CloudAnalysisJobSaveTests {
  private func result(content: String, parsed: ParsedEpisodeAnalysisResponse?) -> CloudAnalysisResult {
    CloudAnalysisResult(
      type: .analysis, content: content, parsedAnalysis: parsed,
      provider: .openai, model: "m", timestamp: Date())
  }

  private func save(_ result: CloudAnalysisResult, in context: ModelContext) {
    CloudAnalysisJobCoordinator.shared.saveToSwiftData(
      result: result, audioURL: "https://example.com/a.mp3", episodeTitle: "E",
      podcastTitle: "P", type: .analysis, context: context)
  }

  @Test func unreadableReplyKeepsTheSavedAnalysis() throws {
    let container = try ModelContainer(
      for: EpisodeAIAnalysis.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    let context = container.mainContext
    let good = try #require(
      CloudAIService.decodeJSON(#"{"overview":"good"}"#, as: ParsedEpisodeAnalysisResponse.self))

    save(result(content: "first", parsed: good), in: context)
    save(result(content: "{\"overview\": \"trunc", parsed: nil), in: context)

    let row = try #require(try context.fetch(FetchDescriptor<EpisodeAIAnalysis>()).first)
    #expect(row.parsedAnalysis?.overview == "good")
    #expect(row.rawResponse == "first")
  }
}
