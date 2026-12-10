//
//  TranscriptBackgroundTask.swift
//  PodcastAnalyzer
//
//  Keeps transcripts the user started running after they leave the app. One
//  continued-processing task covers the whole queue; the system shows its
//  progress in a Live Activity. LongRunningIntent can't do this from a button in
//  the app: Button(intent:) runs the intent in-process, without the system
//  context that extends its runtime.
//

#if os(iOS)
import BackgroundTasks
import OSLog
#endif
import Foundation
import Observation

extension TranscriptManager {
  /// Call when someone starts transcripts, while the app is on screen. If the
  /// system declines, jobs pause in the background and carry on in the app.
  func keepRunningInBackground() {
    #if os(iOS)
    TranscriptBackgroundTask.shared.begin()
    #endif
  }

  /// Call when the app is back on screen: jobs whose background task ended early
  /// get a new one, so leaving again doesn't pause them.
  func resumeRunningInBackground() {
    #if os(iOS)
    TranscriptBackgroundTask.shared.beginAgainIfEndedEarly()
    #endif
  }
}

/// One progress fraction for a whole job. Downloading the episode and the speech
/// model fill the first fifth when they're needed; transcribing fills the rest.
/// It never goes back, since the system ends tasks that look stuck.
struct TranscriptOverallProgress {
  private(set) var fraction = 0.0
  private var transcribingFrom: Double?

  mutating func update(_ status: TranscriptJobStatus, episodeDownload: Double) {
    let reached: Double
    switch status {
    case .waitingForDownload: reached = 0.1 * episodeDownload
    case .downloadingModel(let progress): reached = 0.1 + 0.1 * progress
    case .transcribing(let progress):
      let start = transcribingFrom ?? fraction
      transcribingFrom = start
      reached = start + (1 - start) * progress
    case .completed, .failed: reached = 1
    case .queued: return
    }
    fraction = max(fraction, min(reached, 1))
  }
}

struct TranscriptJobSnapshot: Equatable, Sendable {
  let id: String
  let title: String
  let status: TranscriptJobStatus
  /// How much of the episode has downloaded, while the job waits for it.
  let download: Double
}

/// The Live Activity's bar for the whole queue, measured in jobs.
struct TranscriptQueueProgress {
  private var jobs: [String: TranscriptOverallProgress] = [:]
  private var done = 0.0
  private var quietTicks = 0
  private(set) var shown = 0.0
  var total: Double { Double(jobs.count) }

  mutating func update(_ inFlight: [TranscriptJobSnapshot]) {
    // A job no longer in flight is over, however it ended; a retry starts fresh.
    let running = Set(inFlight.map(\.id))
    for id in jobs.keys where !running.contains(id) { jobs[id] = TranscriptOverallProgress() }
    var now = total - Double(jobs.keys.count(where: running.contains))
    for job in inFlight {
      jobs[job.id, default: TranscriptOverallProgress()].update(job.status, episodeDownload: job.download)
      now += jobs[job.id]?.fraction ?? 0
    }
    guard now != done else { return }
    // Ticks put the bar ahead of the work. Spreading the work left over the bar
    // left keeps it moving, where waiting for the work to catch up would stall it.
    if now > done { shown += (total - shown) * (now - done) / (total - done) }
    done = now
    quietTicks = 0
  }

  /// Call every 5 seconds. Engines can't measure some steps, such as loading a
  /// model or uploading, and the system ends a task whose progress stands still.
  /// Moves the bar a hair for up to three minutes of silence; past that the job
  /// may really be stuck.
  mutating func tick() {
    quietTicks += 1
    if (2...37).contains(quietTicks) { shown += (total - shown) * 0.001 }
  }
}

#if os(iOS)
@MainActor
final class TranscriptBackgroundTask {
  static let shared = TranscriptBackgroundTask()

  /// Info.plist permits `<prefix>.*`. Each request needs its own identifier:
  /// the system kills an app that registers one twice.
  private static let identifierPrefix = "com.jn.PodcastAnalyzer.transcribe"
  private let logger = Logger(subsystem: "com.podcast.analyzer", category: "TranscriptBackgroundTask")

  private var running: BGContinuedProcessingTask?
  private var followTask: Task<Void, Never>?
  private var pendingIdentifier: String?
  private var endedEarly = false
  private var progress = TranscriptQueueProgress()

  func beginAgainIfEndedEarly() {
    guard endedEarly else { return }
    begin()
  }

  func begin() {
    endedEarly = false
    // A running task picks up new jobs by itself.
    guard running == nil, let current = Self.current(in: Self.jobsInFlight()) else { return }
    if let pendingIdentifier {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: pendingIdentifier)
    }
    let identifier = "\(Self.identifierPrefix).\(UUID().uuidString)"
    pendingIdentifier = identifier
    // `.main`: the handler is main-actor isolated and traps on any other queue.
    let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
      guard let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
      TranscriptBackgroundTask.shared.run(task)
    }
    guard registered else {
      logger.error("Background transcription identifier isn't permitted in Info.plist")
      return
    }
    let subtitle = Self.subtitle(for: current.status)
    Task {
      do {
        try await Self.submit(identifier: identifier, title: current.title, subtitle: subtitle)
        logger.notice("Background transcription requested")
      } catch {
        logger.error("Background transcription declined: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
      }
    }
  }

  /// Off the main thread, as submitTaskRequest asks.
  @concurrent
  private static func submit(identifier: String, title: String, subtitle: String) async throws {
    try await BGTaskScheduler.shared.submitTaskRequest(
      BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle))
  }

  private func run(_ task: BGContinuedProcessingTask) {
    guard running == nil else { return task.setTaskCompleted(success: true) }
    logger.notice("Background transcription running")
    running = task
    pendingIdentifier = nil
    task.expirationHandler = Self.onAnyQueue { TranscriptBackgroundTask.shared.expire() }
    followTask = Task {
      await follow(task)
      if !Task.isCancelled { finish(success: true) }
    }
  }

  /// Mirrors the queue into the task until nothing is left to transcribe.
  private func follow(_ task: BGContinuedProcessingTask) async {
    progress = TranscriptQueueProgress()
    let ticking = Task {
      while (try? await Task.sleep(for: .seconds(5))) != nil {
        // Download progress isn't observable, so `Observations` misses it.
        progress.update(Self.jobsInFlight())
        progress.tick()
        show(on: task)
      }
    }
    defer { ticking.cancel() }
    for await jobs in Observations({ Self.jobsInFlight() }) {
      guard let current = Self.current(in: jobs) else { return }
      progress.update(jobs)
      show(on: task)
      let subtitle = Self.subtitle(for: current.status)
      if task.title != current.title || task.subtitle != subtitle {
        task.updateTitle(current.title, subtitle: subtitle)
      }
    }
  }

  private func show(on task: BGContinuedProcessingTask) {
    let unitsPerJob = 100_000.0
    task.progress.totalUnitCount = Int64(progress.total * unitsPerJob)
    task.progress.completedUnitCount = Int64(progress.shown * unitsPerJob)
  }

  /// The system doesn't say whether someone cancelled or it took the time back,
  /// so the jobs stay: they pause with the app and carry on when it's opened.
  private func expire() {
    logger.notice("Background transcription ended early")
    followTask?.cancel()
    endedEarly = true
    if let running {
      running.updateTitle(running.title, subtitle: String.appLocalized("Paused. Open DoDo to continue."))
    }
    finish(success: false)
  }

  private func finish(success: Bool) {
    running?.setTaskCompleted(success: success)
    running = nil
    followTask = nil
  }

  /// BackgroundTasks picks the queue it expires a task on, so the closure it
  /// gets can't be main-actor isolated.
  private nonisolated static func onAnyQueue(_ work: @escaping @MainActor @Sendable () -> Void) -> () -> Void {
    { Task { @MainActor in work() } }
  }

  private static func jobsInFlight() -> [TranscriptJobSnapshot] {
    TranscriptManager.shared.activeJobs.values.filter(\.status.isInFlight).sorted { $0.id < $1.id }.map { job in
      var download = 0.0
      if job.status == .waitingForDownload,
         case .downloading(let progress) = DownloadManager.shared.getDownloadState(
           episodeTitle: job.episodeTitle, podcastTitle: job.podcastTitle) {
        download = progress
      }
      return TranscriptJobSnapshot(id: job.id, title: job.episodeTitle, status: job.status, download: download)
    }
  }

  /// The job the Live Activity names: one being transcribed, else the first.
  private static func current(in jobs: [TranscriptJobSnapshot]) -> TranscriptJobSnapshot? {
    jobs.first { if case .transcribing = $0.status { true } else { false } } ?? jobs.first
  }

  private static func subtitle(for status: TranscriptJobStatus) -> String {
    switch status {
    case .waitingForDownload: String.appLocalized("Downloading episode…")
    case .queued: String.appLocalized("Waiting to transcribe…")
    case .downloadingModel: String.appLocalized("Downloading speech model…")
    case .transcribing, .completed, .failed: String.appLocalized("Transcribing…")
    }
  }
}
#endif
