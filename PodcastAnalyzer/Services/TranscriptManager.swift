//
//  TranscriptManager.swift
//  PodcastAnalyzer
//
//  Manages background transcript generation across the app
//

import AVFoundation
import SwiftData
import Foundation
import OSLog
import Speech
#if os(iOS)
import UIKit
#endif

extension SFSpeechRecognizer {
  /// Async wrapper for `requestAuthorization` that is safe under
  /// MainActor-default isolation. The raw completion handler arrives on a TCC
  /// background queue; a closure literal formed in a MainActor context gets
  /// inferred @MainActor and trips dispatch_assert_queue when invoked there.
  /// Forming the closure inside this `nonisolated` function avoids the
  /// inference — resume is thread-safe by design.
  static nonisolated func requestAuthorizationStatus() async -> SFSpeechRecognizerAuthorizationStatus {
    await withCheckedContinuation { continuation in
      requestAuthorization { continuation.resume(returning: $0) }
    }
  }
}

/// Tracks the status of a transcript generation job
enum TranscriptJobStatus: Equatable {
  /// On-device engines need the audio file; the episode is downloading first.
  case waitingForDownload
  case queued
  case downloadingModel(progress: Double)
  case transcribing(progress: Double)
  case completed
  case failed(error: String)

  /// The episode is still owed a transcript.
  var isInFlight: Bool {
    switch self {
    case .waitingForDownload, .queued, .downloadingModel, .transcribing: true
    case .completed, .failed: false
    }
  }
}

/// Parallel-part progress for split (chunked) Apple Speech transcription.
/// Absent when the audio is short or the user disabled splitting (single pass).
struct TranscriptPartProgress: Equatable, Sendable {
  let completed: Int
  let total: Int
}

/// One episode for `TranscriptManager.queueBatch`.
struct BatchTranscriptItem {
  let episode: PodcastEpisodeInfo
  let podcastTitle: String
  let language: String
}

/// Represents a transcript generation job
struct TranscriptJob: Identifiable {
  let id: String  // podcastTitle + Unit Separator + episodeTitle (same format as episode keys)
  let episodeTitle: String
  let podcastTitle: String
  var audioPath: String
  let audioRemoteURL: String?  // Remote RSS audio URL — used by yap when episode not downloaded
  let language: String?
  let engine: TranscriptEngine?  // nil = use global Settings default
  var status: TranscriptJobStatus = .queued
  var yapServerJobID: String?    // Set once the yap HTTP job is accepted; used to cancel server-side
  var detectedLanguage: String?  // Populated by Whisper auto-detect before full transcription
  var partProgress: TranscriptPartProgress?  // Split-transcription part counts (Apple Speech, chunked)
  var phase: TranscriptionPhase?  // Current pipeline step (prepare/split/transcribe/merge)
  var timeoutSeconds: TimeInterval?  // Active timeout: yap = dynamic wall clock, local = stall limit
}

/// Manages background transcript generation with parallel processing.
///
/// Explicit `@MainActor` because all state (`activeJobs`, `pendingJobs`, etc.) drives
/// UI observation via `@Observable`.  Heavy work is delegated to `TranscriptService`
/// and `WhisperTranscriptService` (both actors), so `await`-ing their methods
/// automatically suspends the caller and runs on the actor's executor.
@MainActor
@Observable
class TranscriptManager {
  static let shared = TranscriptManager()

  let logger = Logger(subsystem: "com.podcast.analyzer", category: "TranscriptManager")

  /// Set at launch so transcription can read each podcast's `transcriptionTerms`
  /// (the SpeechAnalyzer contextual-strings vocabulary) from SwiftData.
  private var modelContainer: ModelContainer?
  func setModelContainer(_ container: ModelContainer) { self.modelContainer = container }

  // Helper to create job ID matching episode key format
  private func makeJobId(podcastTitle: String, episodeTitle: String) -> String {
    EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
  }

  /// Per-podcast transcription vocabulary, looked up by title from SwiftData.
  /// Empty when no container is set or the podcast/terms aren't found.
  func transcriptionTerms(for podcastTitle: String) -> (terms: [String], hosts: [String]) {
    guard let context = modelContainer?.mainContext else { return ([], []) }
    var descriptor = FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.title == podcastTitle }
    )
    descriptor.fetchLimit = 1
    guard let model = (try? context.fetch(descriptor))?.first else { return ([], []) }
    return (model.transcriptionTerms, model.hostNames)
  }

  var activeJobs: [String: TranscriptJob] = [:]
  var isProcessing: Bool = false

  /// Jobs still in flight (queued / downloading model / transcribing). Shared so
  /// the Library, quick-access, and macOS transcribing badges don't each
  /// re-derive the same loop.
  var activeJobCount: Int {
    activeJobs.values.count(where: \.status.isInFlight)
  }

  /// Concurrent jobs per lane. On-device is 1: Apple Speech caps running
  /// recognizers per process (~2, undocumented) and one chunked job already
  /// uses both; Whisper loads a full model per job. Remote is 2: the Yap server
  /// queues extra jobs, and the Yap timeout counts that queue time.
  static let laneWidth: [TranscriptEngine.Lane: Int] = [.onDevice: 1, .remote: 2]

  // Queue for pending jobs
  var pendingJobs: [TranscriptJob] = []
  /// Lane slots by run, not job id: a cancelled run keeps its slot until its
  /// task has actually stopped, because cancellation is cooperative and the
  /// recognizers stay busy until then.
  var runningLanes: [UUID: TranscriptEngine.Lane] = [:]
  /// The current run of each job. A cancelled run that finishes after the same
  /// episode was queued again must not clean up the new run's state.
  var processingTasks: [String: (run: UUID, task: Task<Void, Never>)] = [:]

  // Session-scoped failure counter for yap auto-transcript.
  // After yapFailureLimit consecutive failures for a podcast, auto-queuing is paused
  // for that podcast until the next app launch (manual queue still works).
  var yapConsecutiveFailures: [String: Int] = [:]
  private let yapFailureLimit = 3

  // Per-job timestamp of the last YAP progress update we forwarded to activeJobs.
  // Used to throttle high-frequency poll callbacks to ~4 Hz so the @Observable
  // dictionary doesn't invalidate every SwiftUI consumer on each tick.
  private var lastYapProgressUpdate: [String: Date] = [:]

  // Computed, not `static let`: a stored constant caches the string from the
  // first language the app ran in and never follows an in-app language change.
  static var speechDeniedError: String {
    .appLocalized("Speech recognition permission denied. Enable in Settings > Privacy > Speech Recognition.")
  }
  static var speechRestrictedError: String {
    .appLocalized("Speech recognition is restricted on this device.")
  }

  private init() {}

  // No deinit needed — TranscriptManager is a singleton (static let shared)
  // that lives for the app's lifetime. Tasks are cancelled via cancelAll().

  // MARK: - Public API

  /// Queues a transcript generation job
  func queueTranscript(
    episodeTitle: String, podcastTitle: String, audioPath: String,
    audioRemoteURL: String? = nil, language: String?,
    engine: TranscriptEngine? = nil
  ) {
    let jobId = makeJobId(podcastTitle: podcastTitle, episodeTitle: episodeTitle)

    if let existing = activeJobs[jobId] {
      if case .failed = existing.status {
        // Allow retry: remove the failed job so a new one can be queued
        activeJobs.removeValue(forKey: jobId)
        logger.info("Retrying failed transcript job for: \(episodeTitle, privacy: .public)")
      } else {
        logger.info("Transcript job already exists for: \(episodeTitle, privacy: .public)")
        return
      }
    }

    let job = TranscriptJob(
      id: jobId,
      episodeTitle: episodeTitle,
      podcastTitle: podcastTitle,
      audioPath: audioPath,
      audioRemoteURL: audioRemoteURL,
      language: language,
      engine: engine
    )

    pendingJobs.append(job)
    activeJobs[jobId] = job
    logger.notice("Queued transcript job for: \(episodeTitle, privacy: .public)")
    startProcessingIfNeeded()
  }

  /// Auto-enqueue variant that no-ops when the episode already has a caption file
  /// on disk. Use this from non-user-initiated paths (post-download hook, feed
  /// refresh, opt-in backfill). Manual "Generate Transcript" buttons should keep
  /// calling `queueTranscript` so the user can intentionally replace a transcript.
  func queueAutoTranscript(
    episodeTitle: String, podcastTitle: String, audioPath: String,
    audioRemoteURL: String? = nil, language: String?,
    engine: TranscriptEngine? = nil
  ) {
    let jobId = makeJobId(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
    if let status = activeJobs[jobId]?.status, status.isInFlight || status == .completed {
      return  // already in flight or done; queueTranscript handles retry of .failed
    }

    guard !TranscriptStore.shared.exists(episodeTitle: episodeTitle, podcastTitle: podcastTitle) else {
      logger.info("Auto-transcript skipped — caption already exists: \(episodeTitle, privacy: .public)")
      return
    }
    queueTranscript(
      episodeTitle: episodeTitle,
      podcastTitle: podcastTitle,
      audioPath: audioPath,
      audioRemoteURL: audioRemoteURL,
      language: language,
      engine: engine
    )
  }

  /// Queues every item that has no transcript yet.
  func queueBatch(_ items: [BatchTranscriptItem], engine: TranscriptEngine) {
    let existing = TranscriptStore.shared.existingEpisodeIds()
    for item in items {
      let id = makeJobId(podcastTitle: item.podcastTitle, episodeTitle: item.episode.title)
      guard !existing.contains(id), activeJobs[id]?.status.isInFlight != true else { continue }
      let localPath = DownloadManager.shared.getLocalPath(
        episodeTitle: item.episode.title, podcastTitle: item.podcastTitle)
      let language = item.language.isEmpty ? nil : item.language
      guard item.episode.transcriptURL != nil else {
        enqueue(
          episode: item.episode, podcastTitle: item.podcastTitle,
          localPath: localPath, language: language, engine: engine)
        continue
      }
      Task {
        // The publisher's transcript is free and needs no audio; generate
        // only when it fails to download.
        guard await !fetchFeedTranscript(item.episode, podcastTitle: item.podcastTitle) else { return }
        // With nothing in flight, the sheet's own request came too early.
        let needsBackgroundTask = activeJobCount == 0
        enqueue(
          episode: item.episode, podcastTitle: item.podcastTitle,
          localPath: localPath, language: language, engine: engine)
        if needsBackgroundTask { keepRunningInBackground() }
      }
    }
  }

  /// Saves the feed's own transcript (podcast:transcript). False when the
  /// episode has none or the download failed.
  func fetchFeedTranscript(_ episode: PodcastEpisodeInfo, podcastTitle: String) async -> Bool {
    guard let url = episode.transcriptURL.flatMap(URL.init(string:)) else { return false }
    do {
      try await TranscriptDownloadService.shared.downloadTranscript(
        from: url, type: episode.transcriptType ?? "", episodeTitle: episode.title,
        podcastTitle: podcastTitle)
      return true
    } catch {
      logger.warning("Feed transcript failed, generating instead: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  /// Retries a failed job, downloading the episode again if an on-device
  /// engine needs a file that is no longer there.
  func retry(_ job: TranscriptJob) {
    let localPath = FileManager.default.fileExists(atPath: job.audioPath)
      ? job.audioPath
      : DownloadManager.shared.getLocalPath(episodeTitle: job.episodeTitle, podcastTitle: job.podcastTitle)
    enqueue(
      episode: PodcastEpisodeInfo(title: job.episodeTitle, audioURL: job.audioRemoteURL),
      podcastTitle: job.podcastTitle, localPath: localPath,
      language: job.language, engine: job.engine ?? Self.defaultEngine)
  }

  /// On-device engines need the audio file, so an episode without one becomes
  /// a `.waitingForDownload` job that `downloadStatesChanged` moves forward.
  func enqueue(
    episode: PodcastEpisodeInfo, podcastTitle: String, localPath: String?,
    language: String?, engine: TranscriptEngine
  ) {
    guard engine == .yapServer || localPath != nil else {
      let id = makeJobId(podcastTitle: podcastTitle, episodeTitle: episode.title)
      var job = TranscriptJob(
        id: id, episodeTitle: episode.title, podcastTitle: podcastTitle, audioPath: "",
        audioRemoteURL: episode.audioURL, language: language, engine: engine)
      job.status = .waitingForDownload
      // Set before starting the download: a download that fails at once
      // reports straight back through downloadStatesChanged.
      activeJobs[id] = job
      DownloadManager.shared.downloadEpisode(
        episode: episode, podcastTitle: podcastTitle, language: language ?? "en")
      return
    }
    queueTranscript(
      episodeTitle: episode.title, podcastTitle: podcastTitle, audioPath: localPath ?? "",
      audioRemoteURL: episode.audioURL, language: language, engine: engine)
  }

  /// Called on every change to `DownloadManager.downloadStates`: queues jobs
  /// whose download landed and fails those whose download failed.
  func downloadStatesChanged(_ states: [String: DownloadState]) {
    var queuedAny = false
    for job in activeJobs.values where job.status == .waitingForDownload {
      switch states[job.id] {
      case .downloaded(let path):
        var ready = job
        ready.audioPath = path
        ready.status = .queued
        activeJobs[job.id] = ready
        pendingJobs.append(ready)
        queuedAny = true
      case .failed(let error):
        activeJobs[job.id]?.status = .failed(
          error: String(format: .appLocalized("Download failed: %@"), error))
      default:
        break
      }
    }
    if queuedAny { startProcessingIfNeeded() }
  }

  // MARK: - Automatic transcription

  /// A download that may be owed an automatic transcript.
  struct DownloadedEpisode: Equatable {
    let podcastTitle: String
    let episodeTitle: String
    let localPath: String
    let downloadedDate: Date?
  }

  /// The downloads the user asked to have transcribed automatically, through
  /// "Transcribe Downloads" or by following the show, that still lack one.
  nonisolated static func autoTranscribeBacklog(
    _ downloads: [DownloadedEpisode], followedShows: Set<String>,
    transcribeAllDownloads: Bool, transcribed: Set<String>, since cutoff: Date
  ) -> [DownloadedEpisode] {
    downloads.filter { download in
      (transcribeAllDownloads || followedShows.contains(download.podcastTitle))
        && (download.downloadedDate ?? .distantPast) >= cutoff
        && !transcribed.contains(EpisodeKeyUtils.makeKey(
          podcastTitle: download.podcastTitle, episodeTitle: download.episodeTitle))
    }
  }

  /// New episodes of a show the user follows: take the feed's transcript when
  /// it has one, otherwise transcribe from the feed URL on a Yap server. On-device
  /// engines wait for the download (`autoTranscribeDownload`).
  func autoTranscribeNewEpisodes(_ episodes: [PodcastEpisodeInfo], podcastTitle: String, language: String) {
    let useFeedTranscripts = SubtitleSettingsManager.shared.autoDownloadTranscripts
    let yap = engineForAutoEnqueue(podcastTitle: podcastTitle) == .yapServer
    for episode in episodes where !isGenerating(episodeTitle: episode.title, podcastTitle: podcastTitle) {
      Task {
        if useFeedTranscripts, await fetchFeedTranscript(episode, podcastTitle: podcastTitle) { return }
        guard yap else { return }
        queueAutoTranscript(
          episodeTitle: episode.title, podcastTitle: podcastTitle, audioPath: "",
          audioRemoteURL: episode.audioURL, language: language.isEmpty ? nil : language,
          engine: .yapServer)
      }
    }
  }

  /// A download just landed. Transcribe it if the user wants downloads, or
  /// this show, transcribed automatically and the power gates allow it now.
  /// A download skipped here is picked up by `catchUpAutoTranscripts`.
  func autoTranscribeDownload(
    episodeTitle: String, podcastTitle: String, localPath: String, language: String?
  ) {
    guard SubtitleSettingsManager.shared.autoGenerateTranscripts || followsShow(podcastTitle),
          let engine = engineForAutoEnqueue(podcastTitle: podcastTitle)
    else { return }
    queueAutoTranscript(
      episodeTitle: episodeTitle, podcastTitle: podcastTitle, audioPath: localPath,
      language: language, engine: engine)
  }

  /// Queues the automatic transcripts that never ran for the last week's
  /// downloads: the download landed on battery or in Low Power Mode, or the
  /// app quit first. Runs at launch and when the device starts charging.
  func catchUpAutoTranscripts() {
    guard let context = modelContainer?.mainContext else { return }
    let shows = (try? context.fetch(FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.isSubscribed }))) ?? []
    let followed = Set(shows.filter(\.autoTranscribeNewEpisodes).map(\.title))
    let transcribeAll = SubtitleSettingsManager.shared.autoGenerateTranscripts
    guard transcribeAll || !followed.isEmpty else { return }

    let languages = Dictionary(
      shows.map { ($0.title, $0.feedLanguage) }, uniquingKeysWith: { first, _ in first })
    let downloads = ((try? context.fetch(FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.localAudioPath != nil }))) ?? [])
      .compactMap { model in
        model.localAudioPath.map {
          DownloadedEpisode(
            podcastTitle: model.podcastTitle, episodeTitle: model.episodeTitle,
            localPath: $0, downloadedDate: model.downloadedDate)
        }
      }
    let backlog = Self.autoTranscribeBacklog(
      downloads, followedShows: followed, transcribeAllDownloads: transcribeAll,
      transcribed: TranscriptStore.shared.existingEpisodeIds(),
      since: .now.addingTimeInterval(-7 * 86_400))

    for episode in backlog where FileManager.default.fileExists(atPath: episode.localPath) {
      guard let engine = engineForAutoEnqueue(podcastTitle: episode.podcastTitle) else { continue }
      let language = languages[episode.podcastTitle] ?? ""
      queueAutoTranscript(
        episodeTitle: episode.episodeTitle, podcastTitle: episode.podcastTitle,
        audioPath: episode.localPath, language: language.isEmpty ? nil : language, engine: engine)
    }
    if !backlog.isEmpty {
      logger.notice("Auto-transcript catch-up: \(backlog.count, privacy: .public) downloads without a transcript")
    }
  }

  private func followsShow(_ podcastTitle: String) -> Bool {
    guard let context = modelContainer?.mainContext else { return false }
    var descriptor = FetchDescriptor<PodcastInfoModel>(predicate: #Predicate {
      $0.title == podcastTitle && $0.isSubscribed && $0.autoTranscribeNewEpisodes
    })
    descriptor.fetchLimit = 1
    return ((try? context.fetchCount(descriptor)) ?? 0) > 0
  }

  /// Checks if a transcript is being generated for an episode. Every pending
  /// and running job has an `activeJobs` entry, so its status is authoritative.
  func isGenerating(episodeTitle: String, podcastTitle: String) -> Bool {
    let jobId = makeJobId(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
    return activeJobs[jobId]?.status.isInFlight ?? false
  }

  /// Cancels all pending and running transcript jobs.
  func cancelAll() {
    for (jobId, current) in processingTasks {
      if let yapServerJobID = activeJobs[jobId]?.yapServerJobID {
        cancelYapServerJob(serverJobID: yapServerJobID)
      }
      current.task.cancel()
    }
    processingTasks.removeAll()
    pendingJobs.removeAll()
    activeJobs.removeAll()
    isProcessing = false
    logger.info("All transcript jobs cancelled")
  }

  /// Cancels a pending or active transcript job
  func cancelJob(episodeTitle: String, podcastTitle: String) {
    let jobId = makeJobId(podcastTitle: podcastTitle, episodeTitle: episodeTitle)

    pendingJobs.removeAll { $0.id == jobId }

    // Cancel server-side yap job if one was submitted
    if let yapServerJobID = activeJobs[jobId]?.yapServerJobID {
      cancelYapServerJob(serverJobID: yapServerJobID)
    }

    activeJobs.removeValue(forKey: jobId)

    if let current = processingTasks.removeValue(forKey: jobId) {
      current.task.cancel()
      logger.info("Cancelled running transcript job for: \(episodeTitle, privacy: .public)")

      if processingTasks.isEmpty && pendingJobs.isEmpty {
        isProcessing = false
      }
    }
  }

  /// The engine picked in Settings.
  static var defaultEngine: TranscriptEngine {
    TranscriptEngine(rawValue: UserDefaults.standard.string(forKey: "transcriptEngine") ?? "") ?? .appleSpeech
  }

  // MARK: - Auto-transcribe engine resolution

  /// Resolution outcome for `resolveAutoTranscribeEngine`. Callers should treat
  /// `.blocked` as a UI affordance: show the one-time battery warning and, on
  /// user opt-in, call `setAllowLocalOnBattery(true)` and try again.
  enum AutoTranscribeEngineDecision: Sendable {
    case yap
    case local(TranscriptEngine)
    case blocked(reason: String)
  }

  /// Session-scoped consent to run local transcription on battery. Not persisted
  /// — the user must re-confirm every cold launch, so the warning isn't lost.
  private(set) var allowLocalOnBattery: Bool = false

  /// Set by the one-time battery-warning dialog. Resets to `false` at next launch.
  func setAllowLocalOnBattery(_ allow: Bool) {
    allowLocalOnBattery = allow
    if allow {
      logger.info("User opted in to local transcription on battery for this session.")
    }
  }

  /// Resolves the engine for an auto-enqueue path (post-download hook, feed
  /// refresh) and applies non-UI gates: Low Power Mode skip, YAP per-podcast
  /// failure cooldown. Returns the engine to enqueue with, or nil to skip.
  /// Call sites should treat nil as "don't auto-enqueue right now" — *not* as
  /// an error worth surfacing.
  func engineForAutoEnqueue(podcastTitle: String) -> TranscriptEngine? {
    guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return nil }
    switch resolveAutoTranscribeEngine() {
    case .yap:
      return canAutoQueueYap(podcastTitle: podcastTitle) ? .yapServer : nil
    case .local(let local):
      return local
    case .blocked:
      return nil
    }
  }

  /// Decides which engine should handle a new auto-transcribe job *right now*,
  /// given the current YAP server config and device power state. Pure function
  /// — does not enqueue. Call this before `queueTranscript(...)` so that an
  /// auto-enqueue path (feed refresh, post-download hook, backfill sheet) can
  /// surface the battery warning before consuming the user's battery.
  func resolveAutoTranscribeEngine() -> AutoTranscribeEngineDecision {
    // The engine picked in Settings decides. A saved URL can't: serverURL has a
    // non-empty default, so every device would look like it has a Yap server.
    // Battery is irrelevant for YAP (work happens server-side).
    let local = Self.defaultEngine
    if local == .yapServer {
      return .yap
    }

    // Local engines are gated by charging or session opt-in.

    #if os(iOS)
    if PowerMonitor.shared.isCharging || allowLocalOnBattery {
      return .local(local)
    }
    return .blocked(reason: .appLocalized("This device isn't charging."))
    #else
    // macOS: PowerMonitor reports !isCharging always; treat as unrestricted.
    return .local(local)
    #endif
  }

  // MARK: - Processing

  static func nextRunnable(
    pending: [TranscriptEngine.Lane], running: [TranscriptEngine.Lane]
  ) -> Int? {
    pending.firstIndex { lane in
      running.count(where: { $0 == lane }) < laneWidth[lane, default: 1]
    }
  }

  func startProcessingIfNeeded() {
    while let index = Self.nextRunnable(
      pending: pendingJobs.map { ($0.engine ?? Self.defaultEngine).lane },
      running: Array(runningLanes.values)
    ) {
      let job = pendingJobs.remove(at: index)
      let engine = job.engine ?? Self.defaultEngine
      let run = UUID()
      runningLanes[run] = engine.lane
      isProcessing = true

      let task = Task { [weak self] in
        guard let self else { return }
        // iOS background grace window, so a quick app switch doesn't freeze
        // the job. Longer absences suspend it; withStallTimeout doesn't count
        // that time.
        #if os(iOS)
        var bgTaskID: UIBackgroundTaskIdentifier = .invalid
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "Transcript") {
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
        await self.processJob(job, engine: engine, run: run)
      }
      processingTasks[job.id] = (run, task)
    }
  }
}

// Split from the class body to keep it a readable size; same file, so these
// still reach its private state.
extension TranscriptManager {
  // MARK: - Yap auto-transcript helpers

  /// Yap-server timeout scaled to episode length: ≤1h → 3 min, 2h → 5 min,
  /// capped at 10 min. Unknown duration → 5 min.
  /// ponytail: linear duration/24 hits both requested anchors; tune the
  /// divisor if server throughput changes.
  nonisolated static func yapTimeout(forDuration duration: TimeInterval?) -> TimeInterval {
    guard let duration, duration.isFinite, duration > 0 else { return 300 }
    return min(max(duration / 24, 180), 600)
  }

  /// Returns `true` when the podcast has not hit the consecutive-failure cap for
  /// automatic yap transcript queuing. Manual queuing is always allowed.
  func canAutoQueueYap(podcastTitle: String) -> Bool {
    (yapConsecutiveFailures[podcastTitle] ?? 0) < yapFailureLimit
  }

  func setYapProgress(jobID: String, progress: Double) {
    // Monotonic guard: never let a late-arriving callback regress progress.
    guard case .transcribing(let current) = activeJobs[jobID]?.status,
          progress > current else { return }
    // Throttle: forward progress at most every 0.25s unless it jumps ≥5% or hits 100%.
    // Without this, YAP's poll loop fires several updates per second and every
    // @Observable consumer of activeJobs re-renders on each tick.
    let now = Date()
    let last = lastYapProgressUpdate[jobID] ?? .distantPast
    let elapsed = now.timeIntervalSince(last)
    let delta = progress - current
    guard elapsed >= 0.25 || delta >= 0.05 || progress >= 1.0 else { return }
    lastYapProgressUpdate[jobID] = now
    activeJobs[jobID]?.status = .transcribing(progress: progress)
  }

  /// Sends DELETE /transcriptions/{id} to the yap server for a given server job ID.
  private func cancelYapServerJob(serverJobID: String) {
    let serverURL = YapServerSettings.shared.serverURL
    let apiKey = YapServerSettings.shared.apiKey
    guard !serverURL.isEmpty, let base = URL(string: serverURL) else { return }
    Task {
      let service = YapTranscriptService()
      await service.cancelJob(serverJobID: serverJobID, baseURL: base, apiKey: apiKey.isEmpty ? nil : apiKey)
    }
  }
}
