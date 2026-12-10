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

@MainActor
@Suite("Transcript queue progress")
struct TranscriptQueueProgressTests {
  private func job(_ id: String, _ status: TranscriptJobStatus, download: Double = 0) -> TranscriptJobSnapshot {
    TranscriptJobSnapshot(id: id, title: id, status: status, download: download)
  }

  @Test("After a long silent step, the first real progress moves the bar at once")
  func movesAfterSilence() {
    var queue = TranscriptQueueProgress()
    queue.update([job("A", .transcribing(progress: 0))])
    for _ in 0..<100 { queue.tick() }
    let quiet = queue.shown
    #expect(quiet > 0.03 && quiet < 0.04, "ticks stop after three minutes")
    queue.update([job("A", .transcribing(progress: 0.001))])
    #expect(queue.shown > quiet)
    queue.update([job("A", .transcribing(progress: 1))])
    #expect(abs(queue.shown - 1) < 0.0001)
  }

  @Test("Ticks leave the bar alone while progress keeps coming")
  func noTicksWhileMoving() {
    var queue = TranscriptQueueProgress()
    for step in 1...50 {
      queue.update([job("A", .transcribing(progress: Double(step) / 100))])
      queue.tick()
    }
    #expect(abs(queue.shown - 0.5) < 0.0001)
  }

  @Test("A download moves the bar past the three minutes ticks allow")
  func downloadKeepsMoving() {
    var queue = TranscriptQueueProgress()
    var last = -1.0
    for step in 1...100 {
      queue.update([job("A", .waitingForDownload, download: Double(step) / 100)])
      queue.tick()
      #expect(queue.shown > last)
      last = queue.shown
    }
  }

  @Test("A retried job moves the bar again, and the bar never goes back")
  func retryMoves() {
    var queue = TranscriptQueueProgress()
    queue.update([job("A", .transcribing(progress: 0.8)), job("B", .queued)])
    queue.update([job("B", .transcribing(progress: 0.1))])
    var last = queue.shown
    #expect(abs(last - 1.1) < 0.0001)
    queue.update([job("A", .queued), job("B", .transcribing(progress: 0.1))])
    #expect(queue.shown == last)
    for step in 1...9 {
      queue.update([job("A", .transcribing(progress: Double(step) / 10)), job("B", .transcribing(progress: 0.1))])
      #expect(queue.shown > last)
      last = queue.shown
    }
    #expect(last < queue.total)
  }
}
