//
//  LiveTranscriptionRun.swift
//  PodcastAnalyzer
//
//  One pass of speech recognition from a point in an episode, kept a little
//  ahead of the listener.
//

import AVFoundation
import Foundation
import Speech

/// One recognized line, timed on the episode.
nonisolated struct LiveLine: Equatable, Sendable {
  var start: TimeInterval
  var end: TimeInterval
  var text: String
  /// Still being worked out. The recognizer sends better text for the same speech.
  var isDraft = false
}

/// The lines so far, and which parts of the episode they cover.
nonisolated struct LiveLines {
  private(set) var lines: [LiveLine] = []
  private var covered: [ClosedRange<TimeInterval>] = []

  /// A new pass: what it hears replaces drafts an earlier one left behind.
  mutating func begin(at start: TimeInterval) {
    lines.removeAll(where: \.isDraft)
    covered.append(start...start)
  }

  /// `end` is how far the pass has settled, nil while it is still a draft.
  mutating func add(_ new: [LiveLine], settledTo end: TimeInterval?) {
    lines.removeAll { old in
      old.isDraft || new.contains { $0.start < old.end && old.start < $0.end }
    }
    lines = (lines + new).sorted { $0.start < $1.start }
    if let end, let current = covered.popLast() {
      covered.append(current.lowerBound...max(current.upperBound, end))
    }
  }

  /// The pass reached the end of the episode, which can be music or silence.
  mutating func reachedEnd() {
    if let current = covered.popLast() { covered.append(current.lowerBound...(.infinity)) }
  }

  func covers(_ time: TimeInterval) -> Bool { covered.contains { $0.contains(time) } }
}

nonisolated struct LiveTranscriptionRun: Sendable {
  /// The listener went somewhere this pass isn't.
  struct PlayheadLeft: Error {}

  /// How far ahead of the listener to write. Reading further would spend
  /// battery, and data on an episode that isn't downloaded, on speech that may
  /// never be heard.
  static let lead: TimeInterval = 120
  private static let step: TimeInterval = 5

  /// Kept from one pass to the next, with what it has loaded.
  let reader: EpisodeAudioReader
  let locale: Locale
  let terms: [String]
  let start: TimeInterval

  /// Returns at the end of the episode.
  @concurrent
  func transcribe(
    playhead: @escaping @MainActor () -> TimeInterval,
    onLines: @escaping @MainActor ([LiveLine], _ settledTo: TimeInterval?) -> Void
  ) async throws {
    let transcriber = SpeechTranscriber(
      locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults],
      attributeOptions: [.audioTimeRange])
    // A saved transcript can be in the making at the same time, and it takes
    // every recognizer the system hands out by default.
    let analyzer = SpeechAnalyzer(
      modules: [transcriber],
      options: .init(priority: .userInitiated, modelRetention: .lingering, ignoresResourceLimits: true))
    if !terms.isEmpty {
      let context = AnalysisContext()
      context.contextualStrings = [.general: terms]
      try? await analyzer.setContext(context)
    }
    let (inputs, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
    let isCJK = ["zh", "ja", "ko"].contains(locale.language.languageCode?.identifier ?? "")

    do {
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          for try await result in transcriber.results {
            let lines = Self.lines(from: result.text, isDraft: !result.isFinal, isCJK: isCJK)
            await onLines(lines, result.isFinal ? result.range.end.seconds : nil)
          }
        }
        try await analyzer.start(inputSequence: inputs)
        group.addTask {
          let converter = try await AnalyzerInputConverter.converter(compatibleWith: [transcriber])
          try await read(into: feed, converter: converter, playhead: playhead)
          feed.finish()
          try await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        // Reading keeps pace with the listener. Waited for one by one, so that
        // recognition failing ends the pass now, not at the end of the episode.
        while try await group.next() != nil {}
      }
    } catch {
      feed.finish()
      await analyzer.cancelAndFinishNow()
      throw error
    }
  }

  private func read(
    into feed: AsyncStream<AnalyzerInput>.Continuation, converter: AnalyzerInputConverter,
    playhead: @MainActor () -> TimeInterval
  ) async throws {
    var position = start
    while true {
      while true {
        let now = await playhead()
        guard now > start - 1, now < position + Self.step else { throw PlayheadLeft() }
        if position < now + Self.lead { break }
        try await Task.sleep(for: .seconds(1))
      }
      guard let buffer = try await reader.buffer(at: position, seconds: Self.step) else { return }
      let time = AVAudioTime(
        sampleTime: AVAudioFramePosition(position * buffer.format.sampleRate), atRate: buffer.format.sampleRate)
      for input in try converter.convert(buffer, at: time) { feed.yield(input) }
      position += Double(buffer.frameLength) / buffer.format.sampleRate
    }
  }

  private static func lines(from text: AttributedString, isDraft: Bool, isCJK: Bool) -> [LiveLine] {
    let text = isCJK ? ChinesePunctuationRestorer().restore(transcript: text) : text
    return TranscriptSegmenter(isCJK: isCJK, maxLength: isCJK ? 14 : 40)
      .splitTranscriptIntoSegments(transcript: text)
      .compactMap { segment in
        guard let range = segment.audioTimeRange else { return nil }
        // The recognizer spaces its words, which leaves a gap before restored
        // punctuation and lets a line begin with a comma.
        let text = String(segment.characters)
          .replacing(/\s+(?=[，。、？！])/, with: "")
          .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, range.start.isNumeric, range.end.isNumeric else { return nil }
        return LiveLine(start: range.start.seconds, end: range.end.seconds, text: text, isDraft: isDraft)
      }
  }
}
