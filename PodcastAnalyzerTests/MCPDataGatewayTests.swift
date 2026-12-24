//
//  MCPDataGatewayTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("MCP data gateway")
struct MCPDataGatewayTests {

  private func makeContainer() throws -> ModelContainer {
    try ModelContainer(
      for: PodcastInfoModel.self, PodcastEpisodeModel.self, EpisodeDownloadModel.self,
      EpisodeAIAnalysis.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
  }

  @Test("Every engine name the tool schema advertises is accepted")
  func engineNames() {
    #expect(TranscriptEngine(mcpName: "appleSpeech") == .appleSpeech)
    #expect(TranscriptEngine(mcpName: "whisper") == .whisper)
    #expect(TranscriptEngine(mcpName: "yapServer") == .yapServer)
    #expect(TranscriptEngine(mcpName: "nope") == nil)
  }

  @Test("A failed job doesn't answer for the next request")
  func failedJobCanBeRetried() async throws {
    let gateway = MCPDataGateway(modelContainer: try makeContainer())
    let show = "MCP retry \(UUID().uuidString)"
    let key = EpisodeKeyUtils.makeKey(podcastTitle: show, episodeTitle: "E")
    var job = TranscriptJob(
      id: key, episodeTitle: "E", podcastTitle: show, audioPath: "",
      audioRemoteURL: nil, language: nil, engine: nil)
    job.status = .failed(error: "boom")
    TranscriptManager.shared.activeJobs[key] = job
    defer { TranscriptManager.shared.activeJobs[key] = nil }

    // Getting as far as looking the show up means the old job was not returned.
    await #expect(throws: MCPGatewayError.self) {
      try await gateway.generateTranscript(
        podcastTitle: show, episodeTitle: "E", engineRaw: nil, language: nil)
    }
  }

  @Test("Listed episodes carry their own download and analysis state")
  func listedEpisodeState() async throws {
    let container = try makeContainer()
    let context = container.mainContext
    let info = PodcastInfo(
      title: "Show",
      description: nil,
      episodes: [PodcastEpisodeInfo(title: "A"), PodcastEpisodeInfo(title: "B")],
      rssUrl: "https://example.com/feed",
      imageURL: "",
      language: "en"
    )
    context.insertPodcast(info)
    let download = EpisodeDownloadModel(episodeTitle: "A", podcastTitle: "Show", audioURL: "")
    download.isCompleted = true
    context.insert(download)
    let analysis = EpisodeAIAnalysis(episodeAudioURL: "", episodeTitle: "B", podcastTitle: "Show")
    analysis.rawResponse = "text"
    context.insert(analysis)
    try context.save()

    let stubs = try await MCPDataGateway(modelContainer: container)
      .listEpisodes(podcastTitle: "Show", limit: nil, offset: nil, since: nil)
    let byTitle = Dictionary(uniqueKeysWithValues: stubs.map { ($0.title, $0) })

    #expect(byTitle["A"]?.isCompleted == true)
    #expect(byTitle["A"]?.hasAIAnalysis == false)
    #expect(byTitle["B"]?.isCompleted == false)
    #expect(byTitle["B"]?.hasAIAnalysis == true)
  }
}
