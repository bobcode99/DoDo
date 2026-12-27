//
//  AIAnalysisCoordinator.swift
//  PodcastAnalyzer
//
//  Owns the AI lifecycle for a single episode: on-device quick tags (Apple
//  Foundation Models), cloud BYOK analysis + Q&A streaming, and SwiftData
//  persistence of both result types.
//
//  Extracted from EpisodeDetailViewModel so views observing AI state get
//  scoped @Observable invalidation — a quick-tags state change no longer
//  re-renders views that only read cloud streaming text, and vice versa.
//

import Foundation
import Observation
import OSLog
import SwiftData

#if os(iOS)
import UIKit
#endif

private let logger = Logger(subsystem: "com.podcast.analyzer", category: "AIAnalysisCoordinator")

/// What an owner needs to expose so the coordinator can read transcript state
/// on demand without holding a strong back-reference (and without forcing the
/// owner to thread closures through init).
@MainActor
protocol AIAnalysisTranscriptSource: AnyObject {
  var transcriptText: String { get }
  var transcriptSegments: [TranscriptSegment] { get }
  var hasTranscript: Bool { get }
}

@MainActor @Observable
final class AIAnalysisCoordinator {

  // MARK: - On-Device State

  // MARK: - Cloud State

  var cloudQuestionState: AnalysisState = .idle
  var cloudAnalysisCache = CachedCloudAnalysis()
  /// The question awaiting its answer; nothing else can be asked until then.
  private(set) var pendingQuestion: String?
  /// A question that failed or was stopped, for the view to put back in the field.
  private(set) var returnedQuestion: String?

  @ObservationIgnored
  private var _localCloudAnalysisState: AnalysisState = .idle

  /// Reads the `CloudAnalysisJobCoordinator` snapshot first so a re-opened
  /// detail view picks up the in-flight stream mid-flight; falls back to the
  /// local backing for validation errors and idle/cleared states.
  var cloudAnalysisState: AnalysisState {
    get {
      if let snap = CloudAnalysisJobCoordinator.shared.snapshot(for: cloudJobKey) {
        return snap.state
      }
      return _localCloudAnalysisState
    }
    set { _localCloudAnalysisState = newValue }
  }

  var receivedCharacterCount: Int {
    CloudAnalysisJobCoordinator.shared.snapshot(for: cloudJobKey)?.characterCount ?? 0
  }

  var isStreaming: Bool {
    CloudAnalysisJobCoordinator.shared.snapshot(for: cloudJobKey)?.isStreaming ?? false
  }

  var currentStreamingType: CloudAnalysisType? {
    CloudAnalysisJobCoordinator.shared.snapshot(for: cloudJobKey)?.currentType
  }

  /// Start time of the in-flight job, for the elapsed-time readout.
  var analysisStartedAt: Date? {
    CloudAnalysisJobCoordinator.shared.snapshot(for: cloudJobKey)?.startedAt
  }

  var hasAIAnalysis: Bool {
    cloudAnalysisCache.analysis != nil || !cloudAnalysisCache.questionAnswers.isEmpty
  }

  // MARK: - Inputs (set by owner)

  @ObservationIgnored let episode: PodcastEpisodeInfo
  @ObservationIgnored let podcastTitle: String
  @ObservationIgnored var podcastLanguage: String
  @ObservationIgnored private(set) var modelContext: ModelContext?

  /// Weak owner reference for on-demand transcript reads — avoids a back-cycle
  /// to the view model without forcing escaping closures through init.
  @ObservationIgnored private weak var transcriptSource: AIAnalysisTranscriptSource?

  // MARK: - Task Ownership

  @ObservationIgnored private var cloudQuestionTask: Task<Void, Never>?
  @ObservationIgnored private var cloudJobObserverTask: Task<Void, Never>?

  typealias Asker = (
    _ question: String, _ transcript: String, _ episodeTitle: String, _ podcastLanguage: String?
  ) async throws -> CloudQAResult

  @ObservationIgnored private let isProviderConfigured: () -> Bool
  @ObservationIgnored private let ask: Asker

  private var cloudJobKey: String { episode.audioURL ?? "" }

  // MARK: - Init

  init(
    episode: PodcastEpisodeInfo,
    podcastTitle: String,
    podcastLanguage: String,
    isProviderConfigured: @escaping () -> Bool = { AISettingsManager.shared.hasConfiguredProvider },
    ask: @escaping Asker = {
      try await CloudAIService.shared.askQuestion(
        $0, transcript: $1, episodeTitle: $2, podcastLanguage: $3)
    }
  ) {
    self.isProviderConfigured = isProviderConfigured
    self.ask = ask
    self.episode = episode
    self.podcastTitle = podcastTitle
    self.podcastLanguage = podcastLanguage
  }

  // MARK: - Setup

  /// Attach the owner *after* it is fully initialized. Holding the source as
  /// `weak` keeps the coordinator-↔-owner cycle GC-free.
  func attach(transcriptSource: AIAnalysisTranscriptSource) {
    self.transcriptSource = transcriptSource
  }

  func setModelContext(_ context: ModelContext) {
    self.modelContext = context
  }

  func setPodcastLanguage(_ language: String) {
    self.podcastLanguage = language
  }

  /// Listen for `.cloudAnalysisJobFinished` so a re-opened detail view picks
  /// up the freshly-saved SwiftData row from a job that completed while the
  /// view was off-screen.
  func observeCloudAnalysisJobFinished() {
    cloudJobObserverTask?.cancel()
    cloudJobObserverTask = Task { [weak self] in
      guard let self else { return }
      let myAudioURL = self.cloudJobKey
      let stream = NotificationCenter.default.notifications(named: .cloudAnalysisJobFinished)
      for await note in stream {
        if Task.isCancelled { break }
        guard
          let finishedURL = note.userInfo?["audioURL"] as? String,
          finishedURL == myAudioURL
        else { continue }
        self.loadAIAnalysisFromSwiftData()
      }
    }
  }

  // MARK: - Cloud AI (BYOK)

  /// Generate cloud-based transcript analysis with streaming.
  ///
  /// Delegates the actual work to `CloudAnalysisJobCoordinator.shared`, which
  /// owns the in-flight Task and the live snapshot. The computed properties
  /// `cloudAnalysisState` / `receivedCharacterCount` / `isStreaming` /
  /// `currentStreamingType` are computed against that snapshot, so popping
  /// the detail view does not interrupt the request, and reopening the same
  /// episode resumes the streaming UI mid-flight.
  func generateCloudAnalysis(type: CloudAnalysisType, formatHint: String? = nil) {
    let settings = AISettingsManager.shared

    guard settings.hasConfiguredProvider else {
      cloudAnalysisState = .error(String.appLocalized("No API key configured. Go to Settings > AI Analysis."))
      return
    }

    guard transcriptSource?.hasTranscript ?? false else {
      cloudAnalysisState = .error(String.appLocalized("No transcript available. Generate transcript first."))
      return
    }

    guard let audioURL = episode.audioURL, !audioURL.isEmpty else {
      cloudAnalysisState = .error(String.appLocalized("Episode has no audio URL — cannot key the analysis job."))
      return
    }

    guard let context = modelContext else {
      cloudAnalysisState = .error(String.appLocalized("Model context not available."))
      return
    }

    _localCloudAnalysisState = .idle

    let segments = (transcriptSource?.transcriptSegments ?? []).map { segment in
      QuotesFinder.Segment(startTime: segment.startTime, text: segment.text)
    }

    CloudAnalysisJobCoordinator.shared.startAnalysis(
      audioURL: audioURL,
      transcript: (transcriptSource?.transcriptText ?? ""),
      transcriptSegments: segments,
      episodeTitle: episode.title,
      podcastTitle: podcastTitle,
      type: type,
      podcastLanguage: podcastLanguage,
      formatHint: formatHint,
      speakerBlock: resolveSpeakerContext().promptBlock,
      modelContext: context
    )
  }

  /// Ask a question about the episode using cloud AI
  func askCloudQuestion(_ question: String) {
    guard pendingQuestion == nil,
          !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }

    guard isProviderConfigured() else {
      cloudQuestionState = .error(String.appLocalized("No API key configured. Go to Settings > AI Analysis."))
      return
    }

    guard transcriptSource?.hasTranscript ?? false else {
      cloudQuestionState = .error(String.appLocalized("No transcript available. Generate transcript first."))
      return
    }

    let transcriptSnapshot = (transcriptSource?.transcriptText ?? "")
    let podcastLanguageSnapshot = podcastLanguage

    let episodeTitle = episode.title

    pendingQuestion = question
    returnedQuestion = nil
    cloudQuestionState = .analyzing(progress: 0, message: "")
    cloudQuestionTask = Task { [weak self] in
      guard let self else { return }
      #if os(iOS)
      var bgTaskID: UIBackgroundTaskIdentifier = .invalid
      bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "CloudQA") {
        if bgTaskID != .invalid {
          UIApplication.shared.endBackgroundTask(bgTaskID)
          bgTaskID = .invalid
        }
      }
      defer {
        if bgTaskID != .invalid {
          UIApplication.shared.endBackgroundTask(bgTaskID)
        }
      }
      #endif

      do {
        let result = try await self.ask(
          question, transcriptSnapshot, episodeTitle, podcastLanguageSnapshot)

        guard !Task.isCancelled else { return }
        self.pendingQuestion = nil
        self.cloudAnalysisCache.questionAnswers.append(result)
        self.cloudQuestionState = .completed

        self.saveQAToSwiftData(result)

        logger.info("Cloud Q&A completed successfully - Provider: \(result.provider.displayName), Model: \(result.model)")
      } catch {
        guard !Task.isCancelled else { return }
        self.returnQuestion()
        self.cloudQuestionState = .error(error.localizedDescription)
        logger.error("Cloud Q&A failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Stop waiting for an answer and give the question back.
  func stopCloudQuestion() {
    cloudQuestionTask?.cancel()
    returnQuestion()
    cloudQuestionState = .idle
  }

  private func returnQuestion() {
    returnedQuestion = pendingQuestion
    pendingQuestion = nil
  }

  /// Stop an in-flight analysis without discarding an already-saved result.
  func cancelCloudAnalysis() {
    CloudAnalysisJobCoordinator.shared.cancel(audioURL: cloudJobKey)
    cloudAnalysisState = .idle
  }

  // MARK: - SwiftData Persistence

  /// Load AI analysis from SwiftData on attach.
  ///
  /// Looks up by `episodeAudioURL` (fast path), then falls back to
  /// `episodeTitle + podcastTitle` to survive podcast-host CDN URL drift
  /// (Megaphone/Libsyn/Anchor rewrite tracking URLs over time, so the
  /// stored URL on an old analysis row may no longer equal the current
  /// `episode.audioURL`). When a fallback hits, the stale row's URL is
  /// re-linked so future lookups take the fast path.
  func loadAIAnalysisFromSwiftData() {
    guard let context = modelContext else { return }

    let audioURL = episode.audioURL ?? ""
    let episodeTitle = episode.title
    let podcast = podcastTitle

    // Load cloud analysis
    let cloudDescriptor = FetchDescriptor<EpisodeAIAnalysis>(
      predicate: #Predicate { $0.episodeAudioURL == audioURL }
    )
    var cloudModel = (try? context.fetch(cloudDescriptor))?.first
    if cloudModel == nil, !episodeTitle.isEmpty {
      let titleDescriptor = FetchDescriptor<EpisodeAIAnalysis>(
        predicate: #Predicate {
          $0.episodeTitle == episodeTitle && $0.podcastTitle == podcast
        }
      )
      if let fallback = (try? context.fetch(titleDescriptor))?.first {
        cloudModel = fallback
        if !audioURL.isEmpty, fallback.episodeAudioURL != audioURL {
          fallback.episodeAudioURL = audioURL
          context.saveOrLog()
        }
      }
    }
    if let cloudModel {
      restoreCloudAnalysisFromModel(cloudModel)
    }

  }

  /// Assemble who is speaking, cheapest source first.
  ///
  /// The show roster is user-maintained and authoritative; `podcast:person` is
  /// exact where a feed publishes it; `itunes:author` is a weak host fallback.
  /// Transcript labels are the only source proving who actually speaks, but the
  /// analyze path flattens the transcript to sentences before sending it, so
  /// `transcriptIsLabelled` stays false and the prompt says so explicitly.
  private func resolveSpeakerContext() -> SpeakerContext {
    var roster: [String] = []
    var author: String?
    var feedPeople: [PodcastPerson] = []

    if let context = modelContext {
      let title = podcastTitle
      var descriptor = FetchDescriptor<PodcastInfoModel>(
        predicate: #Predicate { $0.title == title }
      )
      descriptor.fetchLimit = 1
      if let model = (try? context.fetch(descriptor))?.first {
        roster = model.hostNames
        author = model.feedAuthor
        feedPeople = model.feedHostNames.map {
          PodcastPerson(name: $0, role: "host", group: nil)
        }
        if let guid = episode.guid, let guests = model.episodeGuestNames[guid] {
          feedPeople += guests.map { PodcastPerson(name: $0, role: "guest", group: nil) }
        }
      }
    }

    return SpeakerContext.build(
      roster: roster,
      feedPeople: feedPeople,
      author: author,
      transcriptNames: [],
      transcriptIsLabelled: false
    )
  }

  /// Restore cloud analysis cache from SwiftData model
  private func restoreCloudAnalysisFromModel(_ model: EpisodeAIAnalysis) {
    if let parsed = model.parsedAnalysis {
      cloudAnalysisCache.analysis = CloudAnalysisResult(
        type: .analysis,
        content: model.analysisJSON ?? "",
        parsedAnalysis: parsed,
        provider: CloudAIProvider(rawValue: model.provider ?? "") ?? .openai,
        model: model.model ?? "",
        timestamp: model.generatedAt ?? model.updatedAt,
        viaServer: model.provider == DodoServer.providerName
      )
    } else if let raw = model.rawResponse, !raw.isEmpty {
      // Undecodable reply: show it verbatim with a warning rather than an
      // empty tab. `AnalysisResultCardView` renders `content` when
      // `parsedAnalysis` is nil, and Regenerate stays one tap away.
      cloudAnalysisCache.analysis = CloudAnalysisResult(
        type: .analysis,
        content: raw,
        parsedAnalysis: nil,
        provider: CloudAIProvider(rawValue: model.provider ?? "") ?? .openai,
        model: model.model ?? "",
        timestamp: model.generatedAt ?? model.updatedAt,
        jsonParseWarning: CloudAIService.unstructuredResponseWarning,
        viaServer: model.provider == DodoServer.providerName
      )
    }
    cloudAnalysisCache.questionAnswers = model.qaHistory
  }

  /// Save Q&A to SwiftData
  private func saveQAToSwiftData(_ result: CloudQAResult) {
    guard let context = modelContext else { return }
    guard let audioURL = episode.audioURL else { return }

    let descriptor = FetchDescriptor<EpisodeAIAnalysis>(
      predicate: #Predicate { $0.episodeAudioURL == audioURL }
    )

    do {
      let results = try context.fetch(descriptor)
      let model: EpisodeAIAnalysis
      if let existing = results.first {
        model = existing
      } else {
        model = EpisodeAIAnalysis(
          episodeAudioURL: audioURL,
          episodeTitle: episode.title,
          podcastTitle: podcastTitle
        )
        context.insert(model)
      }

      model.addQA(result)

      try context.save()
      logger.info("Q&A saved to SwiftData - Provider: \(result.provider.displayName), Model: \(result.model)")
    } catch {
      logger.error("Failed to save Q&A: \(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: - Cleanup

  /// Cancel coordinator-owned tasks. Note: `cloudQuestionTask` is intentionally
  /// not cancelled so an in-flight answer can finish and persist; the
  /// background-task wrapping inside `askCloudQuestion` bounds suspension on iOS.
  func cleanup() {
    cloudJobObserverTask?.cancel()
    cloudJobObserverTask = nil
  }
}
