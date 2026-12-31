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
import SwiftData

private nonisolated let logger = Logger(subsystem: "com.podcast.analyzer", category: "LiveTranscriber")

@Observable
final class LiveTranscriber {
  static let shared = LiveTranscriber()

  enum Status: Equatable {
    case listening
    /// The speech model for the show's language, 0 to 1. Only needed once.
    case downloadingModel(Double)
    /// Tried again every few seconds.
    case failed
    case noLanguageModel
    /// Too far into an episode that isn't downloaded to fetch over cellular.
    case needsWiFi
    case notAllowed
  }

  private(set) var status = Status.listening
  private(set) var sentences: [TranscriptSentence] = []

  private var episodeID: String?
  private var lines = LiveLines()

  private var playhead: TimeInterval { AudioManager.shared.currentTime }

  private var writing: Task<Void, Never>?
  private var timeout: Task<Void, Never>?

  /// Whoever shows the lines, here or on the watch, asks again every few
  /// seconds. Writing stops soon after nobody does. Lines already written stay
  /// for the next visit.
  func keepWriting(_ episode: PlaybackEpisode, localFile: URL?) {
    if episodeID != episode.id {
      writing?.cancel()
      writing = nil
      episodeID = episode.id
      lines = LiveLines()
      sentences = []
      status = .listening
    }
    if writing == nil {
      writing = Task {
        let canStartOver = await write(episode, localFile: localFile)
        // A cancelled one has been replaced already.
        if canStartOver, !Task.isCancelled { writing = nil }
      }
    }
    timeout?.cancel()
    timeout = Task {
      guard (try? await Task.sleep(for: .seconds(15))) != nil else { return }
      writing?.cancel()
      writing = nil
    }
  }

  /// True when it ended in a way that asking for the audio again could fix.
  private func write(_ episode: PlaybackEpisode, localFile: URL?) async -> Bool {
    guard let remote = URL(string: episode.audioURL) else { return false }
    guard await SFSpeechRecognizer.requestAuthorizationStatus() == .authorized else {
      status = .notAllowed
      return false
    }

    let language = Self.language(Self.feedLanguage(of: episode.podcastTitle), of: episode)
    logger.info("Live transcript in \(language, privacy: .public)")
    let service = TranscriptService(language: language)
    if status != .noLanguageModel, await !service.isModelReady() { status = .downloadingModel(0) }
    for await progress in await service.setupAndInstallAssets() where progress < 1 {
      status = .downloadingModel(progress)
    }
    guard await service.isModelReady() else {
      guard !Task.isCancelled else { return false }
      status = .noLanguageModel
      return true
    }
    let context = TranscriptManager.shared.transcriptionTerms(for: episode.podcastTitle)
    let terms = TranscriptService.buildContextualStrings(
      podcastTitle: episode.podcastTitle, terms: context.terms, hostNames: context.hosts)

    let reader = if let localFile {
      EpisodeAudioReader(localFile: localFile)
    } else {
      EpisodeAudioReader(
        remote: remote, duration: episode.duration.map(Double.init),
        allowsCellular: UserDefaults.standard.bool(forKey: "allowCellularAutoDownload"))
    }
    status = .listening
    while !Task.isCancelled {
      do {
        while lines.covers(playhead) { try await Task.sleep(for: .seconds(1)) }
        let start = playhead
        lines.begin(at: start)
        try await LiveTranscriptionRun(
          reader: reader, locale: await service.targetLocale, terms: terms, start: start
        ).transcribe(playhead: { AudioManager.shared.currentTime }) { new, settledTo in
          self.add(new, settledTo: settledTo, for: episode)
        }
        lines.reachedEnd()
      } catch is LiveTranscriptionRun.PlayheadLeft {
        continue
      } catch {
        guard !Task.isCancelled else { return false }
        logger.error("Live transcript stopped: \(error.localizedDescription, privacy: .public)")
        let urlError = error as? URLError
        status = switch urlError?.networkUnavailableReason {
        case .expensive, .constrained: .needsWiFi
        default: .failed
        }
        // The address an episode was sent on to can expire.
        if urlError?.code == .badServerResponse { return true }
        // Goes on from what is loaded.
        try? await Task.sleep(for: .seconds(5))
      }
    }
    return false
  }

  private func add(_ new: [LiveLine], settledTo end: TimeInterval?, for episode: PlaybackEpisode) {
    guard episodeID == episode.id else { return }
    status = .listening
    lines.add(new, settledTo: end)
    sentences = TranscriptGrouping.groupIntoSentences(lines.lines.map {
      // Numbered by time, so a line keeps its place in the list as its text improves.
      TranscriptSegment(id: Int($0.start * 100), startTime: $0.start, endTime: $0.end, text: $0.text)
    })
  }

  /// Looked up here: a page can ask for lines before it has loaded its show.
  private static func feedLanguage(of podcastTitle: String) -> String {
    let shows = FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.title == podcastTitle })
    return (try? AppIntentsModelStore.container?.mainContext.fetch(shows))?.first?.feedLanguage ?? ""
  }

  /// A show played from the charts has no feed language here, so its own words
  /// tell. Without the links and markup of its notes: they pass for a language
  /// in Latin letters, and outweigh the Chinese around them.
  static func language(_ known: String, of episode: PlaybackEpisode) -> String {
    guard known.isEmpty else { return known }
    let text = [episode.podcastTitle, episode.title, episode.episodeDescription ?? ""].joined(separator: " ")
      .replacing(/<[^>]+>|https?:\S+|\S+@\S+/, with: " ")
    return NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
      ?? Locale.current.language.languageCode?.identifier ?? "en"
  }
}
