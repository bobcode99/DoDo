//
//  ShortcutsRunTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Shortcuts runs")
struct ShortcutsRunTests {
  private func startRun(on service: ShortcutsAIService) async -> Task<String, Error> {
    // A slow CI runner can hold the main actor past the default 120 s timeout.
    let run = Task { try await service.runShortcut(input: "prompt", timeout: 3600) }
    while !service.isProcessing { await Task.yield() }
    return run
  }

  @Test func secondRunIsRefusedAndTheResultArrivesUnaltered() async throws {
    let service = ShortcutsAIService(openURL: { _ in true })
    let first = await startRun(on: service)

    await #expect(throws: ShortcutsError.self) { try await service.runShortcut(input: "other") }

    let callback = try #require(
      URL(string: "podcastanalyzer://x-callback-url/success?result=up%2050%25%20at%20a%252520b"))
    service.handleURL(callback)
    #expect(try await first.value == "up 50% at a%2520b")
  }

  @Test func stopEndsTheRunAndFreesTheNextOne() async throws {
    let service = ShortcutsAIService(openURL: { _ in true })
    let run = await startRun(on: service)

    run.cancel()

    await #expect(throws: CancellationError.self) { try await run.value }
    #expect(!service.isProcessing)
  }
}
