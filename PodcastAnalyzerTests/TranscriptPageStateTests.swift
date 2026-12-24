//
//  TranscriptPageStateTests.swift
//  PodcastAnalyzerTests
//
//  The transcript page's state has to follow both the stored transcript and
//  the job in TranscriptManager. Titles are unique per test, so the shared
//  store and manager hold nothing another suite can see.
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Transcript page state", .serialized)
struct TranscriptPageStateTests {

  private func storedEpisode() throws -> (TranscriptCoordinator, key: String, podcast: String) {
    let container = try ModelContainer(
      for: EpisodeTranscriptModel.self, PodcastInfoModel.self, PodcastEpisodeModel.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    TranscriptStore.shared.setModelContainer(container)
    let podcast = "Page state \(UUID().uuidString)"
    try TranscriptStore.shared.saveTranscript(
      srtContent: "1\n00:00:00,000 --> 00:00:02,000\nHello.\n",
      episodeTitle: "E", podcastTitle: podcast, source: "local")
    let coordinator = TranscriptCoordinator(
      episode: PodcastEpisodeInfo(title: "E"), podcastTitle: podcast, podcastLanguage: "en")
    return (coordinator, EpisodeKeyUtils.makeKey(podcastTitle: podcast, episodeTitle: "E"), podcast)
  }

  private func job(key: String, podcast: String, status: TranscriptJobStatus) -> TranscriptJob {
    var job = TranscriptJob(
      id: key, episodeTitle: "E", podcastTitle: podcast, audioPath: "",
      audioRemoteURL: nil, language: nil, engine: nil)
    job.status = status
    return job
  }

  private func wait(for condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() {
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  @Test("Dismissing a failed regeneration brings the stored transcript back")
  func dismissFailureShowsStoredTranscript() async throws {
    let (coordinator, key, podcast) = try storedEpisode()
    defer {
      coordinator.cleanup()
      try? TranscriptStore.shared.delete(episodeTitle: "E", podcastTitle: podcast)
    }
    TranscriptManager.shared.activeJobs[key] = job(key: key, podcast: podcast, status: .failed(error: "no"))

    coordinator.cancelTranscript()
    try await wait { coordinator.transcriptState == .completed }

    #expect(coordinator.transcriptState == .completed)
    #expect(coordinator.transcriptSource == "local")
    #expect(TranscriptManager.shared.activeJobs[key] == nil)
  }

  @Test("A page reopened during a regeneration shows its progress, then the transcript")
  func observesRunningRegeneration() async throws {
    let (coordinator, key, podcast) = try storedEpisode()
    defer {
      TranscriptManager.shared.activeJobs[key] = nil
      coordinator.cleanup()
      try? TranscriptStore.shared.delete(episodeTitle: "E", podcastTitle: podcast)
    }
    TranscriptManager.shared.activeJobs[key] = job(
      key: key, podcast: podcast, status: .transcribing(progress: 0.5))

    coordinator.checkTranscriptStatus()
    try await wait { coordinator.transcriptState == .transcribing(progress: 0.5) }
    #expect(coordinator.transcriptState == .transcribing(progress: 0.5))

    // Cancelled from the queue sheet.
    TranscriptManager.shared.activeJobs[key] = nil
    try await wait { coordinator.transcriptState == .completed }
    #expect(coordinator.transcriptState == .completed)
  }
}
