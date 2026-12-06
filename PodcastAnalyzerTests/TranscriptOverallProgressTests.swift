//
//  TranscriptOverallProgressTests.swift
//  PodcastAnalyzerTests
//
//  The Live Activity's bar covers a whole transcript job and must never go back.
//

import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Transcript job overall progress")
struct TranscriptOverallProgressTests {
  private func fractions(_ steps: [(TranscriptJobStatus, Double)]) -> [Double] {
    var overall = TranscriptOverallProgress()
    return steps.map { status, download in
      overall.update(status, episodeDownload: download)
      return (overall.fraction * 1000).rounded() / 1000
    }
  }

  @Test("With the audio already there, transcribing fills the whole bar")
  func transcribingOnly() {
    #expect(fractions([
      (.queued, 0), (.transcribing(progress: 0), 0), (.transcribing(progress: 0.5), 0), (.completed, 0),
    ]) == [0, 0, 0.5, 1])
  }

  @Test("Downloads fill the first fifth, and the bar carries on from there")
  func downloadsFirst() {
    #expect(fractions([
      (.waitingForDownload, 0.5), (.waitingForDownload, 1), (.queued, 0),
      (.downloadingModel(progress: 1), 0), (.transcribing(progress: 0), 0), (.transcribing(progress: 0.5), 0),
    ]) == [0.05, 0.1, 0.1, 0.2, 0.2, 0.6])
  }

  @Test("An engine reporting less than before doesn't move the bar back")
  func neverGoesBack() {
    #expect(fractions([
      (.transcribing(progress: 0.6), 0), (.transcribing(progress: 0.4), 0), (.transcribing(progress: 0.7), 0),
    ]) == [0.6, 0.6, 0.7])
  }
}
