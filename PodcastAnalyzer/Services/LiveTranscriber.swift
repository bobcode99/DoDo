//
//  LiveTranscriber.swift
//  PodcastAnalyzer
//
//  Lines for the playing episode, from the playhead on, before anyone has made
//  its transcript. Nothing is saved: the full one is still TranscriptManager's job.
//

import Foundation
import NaturalLanguage
import OSLog
import Speech

private nonisolated let logger = Logger(subsystem: "com.podcast.analyzer", category: "LiveTranscriber")

@Observable
final class LiveTranscriber {
  static let shared = LiveTranscriber()

  enum Status: Equatable {
    case listening
    /// The speech model for the show's language, 0 to 1. Only needed once.
    case downloadingModel(Double)
    case failed
    case notAllowed
  }

  private(set) var status = Status.listening
  private(set) var sentences: [TranscriptSentence] = []

  private var episodeID: String?
  private var lines = LiveLines()

  private var playhead: TimeInterval { AudioManager.shared.currentTime }

  private var openPages = 0
  private var watchTask: Task<Void, Never>?
  private var watchEpisodeID: String?
  private var watchTimeout: Task<Void, Never>?

  /// Runs until cancelled. Lines already written stay for the next visit.
  func follow(_ episode: PlaybackEpisode, language: String, localFile: URL?) async {
    stopForWatch()
    openPages += 1
    defer { openPages -= 1 }
    await write(episode, language: language, localFile: localFile)
  }

  /// The watch can't hold a task here, so it asks again and again, and the
  /// writing ends soon after it stops.
  func keepWriting(_ episode: PlaybackEpisode, language: String, localFile: URL?) {
    guard openPages == 0 else { return }
    if watchEpisodeID != episode.id {
      stopForWatch()
      watchEpisodeID = episode.id
      watchTask = Task { await write(episode, language: language, localFile: localFile) }
    }
    watchTimeout?.cancel()
    watchTimeout = Task {
      guard (try? await Task.sleep(for: .seconds(15))) != nil else { return }
      stopForWatch()
    }
  }

  private func stopForWatch() {
    watchTask?.cancel()
    watchEpisodeID = nil
  }

  private func write(_ episode: PlaybackEpisode, language: String, localFile: URL?) async {
    guard let remote = URL(string: episode.audioURL) else { return }
    if episodeID != episode.id {
      episodeID = episode.id
      lines = LiveLines()
      sentences = []
    }
    status = .listening
    guard await SFSpeechRecognizer.requestAuthorizationStatus() == .authorized else {
      status = .notAllowed
      return
    }

    let service = TranscriptService(language: Self.language(language, of: episode))
    if await !service.isModelReady() { status = .downloadingModel(0) }
    for await progress in await service.setupAndInstallAssets() where progress < 1 {
      status = .downloadingModel(progress)
    }
    let context = TranscriptManager.shared.transcriptionTerms(for: episode.podcastTitle)
    let terms = TranscriptService.buildContextualStrings(
      podcastTitle: episode.podcastTitle, terms: context.terms, hostNames: context.hosts)

    while !Task.isCancelled {
      status = .listening
      do {
        while lines.covers(playhead) { try await Task.sleep(for: .seconds(1)) }
        let start = playhead
        lines.begin(at: start)
        try await LiveTranscriptionRun(
          source: localFile.map { .file($0) } ?? .remote(remote, duration: episode.duration.map(Double.init)),
          locale: await service.targetLocale, terms: terms, start: start
        ).transcribe(playhead: { AudioManager.shared.currentTime }) { new, settledTo in
          self.add(new, settledTo: settledTo, for: episode)
        }
        lines.reachedEnd()
      } catch is LiveTranscriptionRun.PlayheadLeft {
        continue
      } catch {
        guard !Task.isCancelled else { return }
        logger.error("Live transcript stopped: \(error.localizedDescription, privacy: .public)")
        status = .failed
        return
      }
    }
  }

  private func add(_ new: [LiveLine], settledTo end: TimeInterval?, for episode: PlaybackEpisode) {
    guard episodeID == episode.id else { return }
    lines.add(new, settledTo: end)
    sentences = TranscriptGrouping.groupIntoSentences(lines.lines.map {
      // Numbered by time, so a line keeps its place in the list as its text improves.
      TranscriptSegment(id: Int($0.start * 100), startTime: $0.start, endTime: $0.end, text: $0.text)
    })
  }

  /// A show played from the charts has no feed language here, so its own words tell.
  static func language(_ known: String, of episode: PlaybackEpisode) -> String {
    guard known.isEmpty else { return known }
    let text = [episode.podcastTitle, episode.title, episode.episodeDescription ?? ""].joined(separator: " ")
    return NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
      ?? Locale.current.language.languageCode?.identifier ?? "en"
  }
}
