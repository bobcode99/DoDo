//
//  TranscriptManager+Processing.swift
//  PodcastAnalyzer
//
//  Running one transcript job: the Apple Speech, Whisper and Yap paths, the
//  stall timeout local engines run under, and failure messages. Split from
//  TranscriptManager.swift to keep the class body a readable size.
//

import AVFoundation
import Foundation
import OSLog
import Speech
import SwiftData
#if os(iOS)
import UIKit
#endif

extension TranscriptManager {
  /// Local engines (Apple Speech / Whisper) can be slower than real time on
  /// old hardware, so a wall-clock cap would kill legitimate runs. Instead,
  /// treat "no progress event for this long" as a hang.
  private static let localStallSeconds: TimeInterval = 300

  /// Wraps a local-engine progress stream so a stall — no element arriving
  /// within `stallSeconds` — throws instead of hanging the job forever.
  ///
  /// Only time the app is active counts. While iOS has the app suspended
  /// (phone locked, user in another app) the engine is frozen too; counting
  /// that wall-clock time failed healthy jobs with "stalled" the moment the
  /// user came back.
  nonisolated static func withStallTimeout<Element: Sendable>(
    _ stream: AsyncThrowingStream<Element, Error>,
    stallSeconds: TimeInterval,
    label: String,
    tick: Duration = .seconds(5),
    isActive: @escaping @Sendable () async -> Bool = { isAppActive() }
  ) -> AsyncThrowingStream<Element, Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        // Single consumer task; nonisolated(unsafe) silences the false
        // capture-mutation diagnostic from the per-element race below.
        nonisolated(unsafe) var iterator = stream.makeAsyncIterator()
        do {
          while true {
            let element = try await withThrowingTaskGroup(of: Element?.self) { group in
              group.addTask { try await iterator.next() }
              group.addTask {
                var activeIdle: Duration = .zero
                while activeIdle < .seconds(stallSeconds) {
                  try await Task.sleep(for: tick)
                  if await isActive() { activeIdle += tick }
                }
                throw NSError(
                  domain: "TranscriptManager", code: 7,
                  userInfo: [NSLocalizedDescriptionKey: String(
                    format: await String.appLocalized("%@ stalled — no progress for %lld minutes."),
                    label, Int(stallSeconds / 60))]
                )
              }
              let value = try await group.next()!
              group.cancelAll()
              return value
            }
            guard let element else { break }
            continuation.yield(element)
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private static func isAppActive() -> Bool {
    #if os(iOS)
    UIApplication.shared.applicationState == .active
    #else
    true
    #endif
  }

  // One job through whichever engine applies (Apple Speech, Whisper, Yap) plus
  // the shared completion; every path mutates the same job state. TODO: split per engine.
  func processJob(_ job: TranscriptJob, engine: TranscriptEngine, run: UUID) async { // swiftlint:disable:this function_body_length
    func isCurrentRun() -> Bool { processingTasks[job.id]?.run == run }
    // Cancelled before it started: cancelJob already cleared its state, and
    // writing it here would leave a job that never finishes.
    guard isCurrentRun() else {
      runningLanes[run] = nil
      startProcessingIfNeeded()
      return
    }
    var updatedJob = job
    updatedJob.status = .downloadingModel(progress: 0)
    activeJobs[job.id] = updatedJob

    // Key steps log at .notice: iOS keeps those on disk, while .info lines are
    // usually gone by the time a user exports a diagnostic report.
    let startedAt = Date()
    var loggedQuarter = -1
    func logMilestone(_ progress: Double) {
      let quarter = Int(progress * 4)
      guard quarter > loggedQuarter, quarter < 4 else { return }
      loggedQuarter = quarter
      logger.notice("Transcript \(quarter * 25, privacy: .public)% after \(Int(Date().timeIntervalSince(startedAt)), privacy: .public)s: \(job.episodeTitle, privacy: .public)")
    }

    do {
      let audioURL = URL(fileURLWithPath: job.audioPath)
      let fileExists = FileManager.default.fileExists(atPath: job.audioPath)
      let fileMB = ((try? FileManager.default.attributesOfItem(atPath: job.audioPath)[.size] as? Int) ?? 0) / 1_048_576
      logger.notice("Transcript started: \(job.podcastTitle, privacy: .public) / \(job.episodeTitle, privacy: .public) — engine=\(engine.rawValue, privacy: .public) language=\(job.language ?? "default", privacy: .public) file=\(fileExists ? "\(fileMB) MB" : "missing", privacy: .public)")

      // Non-yap engines always need the local file
      if engine != .yapServer && !fileExists {
        throw NSError(
          domain: "TranscriptManager", code: 3,
          userInfo: [NSLocalizedDescriptionKey:
            String(format: .appLocalized("Audio file not found: %@"), job.audioPath)]
        )
      }

      switch engine {

      // MARK: Apple Speech path
      case .appleSpeech:
        // Check speech recognition permission
        let authStatus = SFSpeechRecognizer.authorizationStatus()
        switch authStatus {
        case .denied:
          throw NSError(
            domain: "TranscriptManager", code: 5,
            userInfo: [NSLocalizedDescriptionKey: Self.speechDeniedError]
          )
        case .restricted:
          throw NSError(
            domain: "TranscriptManager", code: 6,
            userInfo: [NSLocalizedDescriptionKey: Self.speechRestrictedError]
          )
        case .notDetermined:
          // Request permission
          let granted = await SFSpeechRecognizer.requestAuthorizationStatus() == .authorized
          if !granted {
            throw NSError(
              domain: "TranscriptManager", code: 5,
              userInfo: [NSLocalizedDescriptionKey: Self.speechDeniedError]
            )
          }
        case .authorized:
          break
        @unknown default:
          break
        }

        try Task.checkCancellation()

        // Bias on-device recognition toward this show's proper nouns / jargon,
        // from the per-podcast Transcription Context vocabulary (PodcastInfoModel).
        let context = transcriptionTerms(for: job.podcastTitle)
        let contextualStrings = TranscriptService.buildContextualStrings(
          podcastTitle: job.podcastTitle, terms: context.terms, hostNames: context.hosts)
        let transcriptService = TranscriptService(
          language: job.language ?? "en-us", contextualStrings: contextualStrings)

        let modelReady = await transcriptService.isModelReady()
        if !modelReady {
          for await progress in await transcriptService.setupAndInstallAssets() {
            activeJobs[job.id]?.status = .downloadingModel(progress: progress)
          }
        } else {
          for await _ in await transcriptService.setupAndInstallAssets() {}
        }

        try Task.checkCancellation()

        guard await transcriptService.isInitialized() else {
          let setupError = await transcriptService.getSetupError()
          let detail = setupError?.localizedDescription ?? .appLocalized("Unknown error")
          throw NSError(
            domain: "TranscriptManager", code: 1,
            userInfo: [NSLocalizedDescriptionKey:
              String(format: .appLocalized("Failed to initialize Apple Speech service: %@"), detail)]
          )
        }

        try Task.checkCancellation()
        activeJobs[job.id]?.status = .transcribing(progress: 0)
        activeJobs[job.id]?.timeoutSeconds = Self.localStallSeconds

        // Single-pass when the user turned off splitting; otherwise chunked
        // parallel parts (which itself falls back to single-pass under 1 min).
        let splitLongAudio = SubtitleSettingsManager.shared.splitLongAudio
        let progressStream = splitLongAudio
          ? await transcriptService.audioToSRTChunkedWithProgress(inputFile: audioURL)
          : await transcriptService.audioToSRTWithProgress(inputFile: audioURL)

        var finalSRTContent: String?
        var lastUIUpdate = Date.distantPast
        for try await progressUpdate in Self.withStallTimeout(
          progressStream, stallSeconds: Self.localStallSeconds, label: "Apple Speech"
        ) {
          let parts = progressUpdate.totalParts > 1
            ? TranscriptPartProgress(
                completed: progressUpdate.completedParts, total: progressUpdate.totalParts)
            : nil
          if progressUpdate.isComplete {
            finalSRTContent = progressUpdate.srtContent
            activeJobs[job.id]?.partProgress = parts
            activeJobs[job.id]?.phase = progressUpdate.phase
            activeJobs[job.id]?.status = .transcribing(progress: 1.0)
          } else {
            let now = Date()
            // Always forward phase transitions promptly (they're rare); throttle
            // only the high-frequency percentage updates.
            let phaseChanged = activeJobs[job.id]?.phase != progressUpdate.phase
            if phaseChanged {
              logger.notice("Transcript phase \(String(describing: progressUpdate.phase), privacy: .public) after \(Int(Date().timeIntervalSince(startedAt)), privacy: .public)s: \(job.episodeTitle, privacy: .public)")
            }
            logMilestone(progressUpdate.progress)
            if phaseChanged || now.timeIntervalSince(lastUIUpdate) >= 0.25 {
              activeJobs[job.id]?.partProgress = parts
              activeJobs[job.id]?.phase = progressUpdate.phase
              activeJobs[job.id]?.status = .transcribing(progress: progressUpdate.progress)
              lastUIUpdate = now
            }
          }
        }

        guard let srtContent = finalSRTContent else {
          throw NSError(
            domain: "TranscriptManager", code: 2,
            userInfo: [NSLocalizedDescriptionKey: String.appLocalized("Transcription produced no content")]
          )
        }

        try TranscriptStore.shared.saveTranscript(
          srtContent: srtContent,
          episodeTitle: job.episodeTitle,
          podcastTitle: job.podcastTitle,
          source: "local"
        )

      // MARK: Whisper path (WhisperKit)
      case .whisper:
        let modelVariant = WhisperModelManager.shared.selectedModel

        if !WhisperModelManager.modelExistsOnDisk(modelVariant) {
          do {
            try await WhisperTranscriptService.downloadModel(
              variant: modelVariant,
              onProgress: { [weak self] progress in
                Task { @MainActor in
                  self?.activeJobs[job.id]?.status = .downloadingModel(progress: progress)
                }
              }
            )
          } catch is CancellationError {
            throw CancellationError()
          } catch {
            throw NSError(
              domain: "TranscriptManager", code: 4,
              userInfo: [
                NSLocalizedDescriptionKey: String(
                  format: .appLocalized("Whisper model download failed: %@"), error.localizedDescription)
              ]
            )
          }
        }

        try Task.checkCancellation()
        activeJobs[job.id]?.status = .transcribing(progress: 0)
        activeJobs[job.id]?.phase = .transcribing
        activeJobs[job.id]?.timeoutSeconds = Self.localStallSeconds

        let whisperService = WhisperTranscriptService()
        var finalSRTContent: String?
        var lastUIUpdate = Date.distantPast

        for try await progressUpdate in Self.withStallTimeout(
          await whisperService.audioToSRTWithProgress(
            inputFile: audioURL,
            modelVariant: modelVariant,
            language: job.language),
          stallSeconds: Self.localStallSeconds, label: "Whisper"
        ) {
          // Capture detected language as soon as Whisper reports it.
          if let lang = progressUpdate.detectedLanguage, activeJobs[job.id]?.detectedLanguage == nil {
            activeJobs[job.id]?.detectedLanguage = lang
            logger.notice("Whisper detected language \(lang, privacy: .public): \(job.episodeTitle, privacy: .public)")
          }
          if progressUpdate.isComplete {
            finalSRTContent = progressUpdate.srtContent
            activeJobs[job.id]?.status = .transcribing(progress: 1.0)
          } else {
            let now = Date()
            logMilestone(progressUpdate.progress)
            if now.timeIntervalSince(lastUIUpdate) >= 0.25 {
              activeJobs[job.id]?.status = .transcribing(progress: progressUpdate.progress)
              lastUIUpdate = now
            }
          }
        }

        guard let srtContent = finalSRTContent else {
          throw NSError(
            domain: "TranscriptManager", code: 2,
            userInfo: [NSLocalizedDescriptionKey:
              String.appLocalized("Whisper transcription produced no content")]
          )
        }

        try TranscriptStore.shared.saveTranscript(
          srtContent: srtContent,
          episodeTitle: job.episodeTitle,
          podcastTitle: job.podcastTitle,
          source: "local"
        )

      // MARK: Yap Server path
      case .yapServer:
        // No model download needed — jump straight to transcribing
        activeJobs[job.id]?.status = .transcribing(progress: 0)

        logger.info("[YapServer] job.language=\(job.language ?? "<nil>", privacy: .public) for \(job.episodeTitle, privacy: .public)")

        let serverURL = await MainActor.run { YapServerSettings.shared.serverURL }
        let apiKey = await MainActor.run { YapServerSettings.shared.apiKey }
        let key = apiKey.isEmpty ? nil : apiKey

        // Dynamic timeout scaled to episode length (see yapTimeout).
        let audioDuration: TimeInterval? = fileExists
          ? try? await AVURLAsset(url: audioURL).load(.duration).seconds
          : nil
        let timeout = Self.yapTimeout(forDuration: audioDuration)
        activeJobs[job.id]?.timeoutSeconds = timeout

        // Forward the global subtitle settings so Yap uses the same music
        // detection behavior as the local Apple Speech path.
        let detectMusic = await MainActor.run { SubtitleSettingsManager.shared.enableMusicDetection }
        let musicSensitivity = await MainActor.run {
          SubtitleSettingsManager.shared.musicDetectionSensitivity.rawValue
        }

        guard let base = URL(string: serverURL) else {
          throw YapError.invalidServerURL
        }

        let yapService = YapTranscriptService()
        let jobID = job.id
        try await yapService.ensureReachable(baseURL: base, apiKey: key)

        // Submit first, then store the server job ID synchronously on the @MainActor
        // before polling begins — this eliminates the race where cancel() fires
        // while yapServerJobID is still nil.
        let yapJobID: String
        if fileExists {
          yapJobID = try await yapService.submitJob(
            audioURL: audioURL, locale: job.language, baseURL: base, apiKey: key,
            name: job.episodeTitle,
            detectMusic: detectMusic,
            musicSensitivity: musicSensitivity)
        } else if let remoteURLString = job.audioRemoteURL, !remoteURLString.isEmpty {
          yapJobID = try await yapService.submitRemoteURLJob(
            remoteURL: remoteURLString, locale: job.language, baseURL: base, apiKey: key,
            name: job.episodeTitle,
            detectMusic: detectMusic,
            musicSensitivity: musicSensitivity)
        } else {
          throw NSError(
            domain: "TranscriptManager", code: 3,
            userInfo: [NSLocalizedDescriptionKey:
              String.appLocalized("No local file or remote URL available for yap transcription")]
          )
        }

        // Back on @MainActor — store before polling so cancelJob() can reach the server
        activeJobs[job.id]?.yapServerJobID = yapJobID
        logger.info("[YapServer] server job id=\(yapJobID, privacy: .public) stored for \(job.episodeTitle, privacy: .public)")

        try Task.checkCancellation()

        let onProgress: @Sendable (Double) -> Void = { [self] progress in
          Task { [self] in
            await self.setYapProgress(jobID: jobID, progress: progress)
          }
        }

        let srtContent = try await yapService.streamEvents(
          jobID: yapJobID, baseURL: base, apiKey: key, timeout: timeout, onProgress: onProgress
        )

        activeJobs[job.id]?.status = .transcribing(progress: 1.0)
        yapConsecutiveFailures[job.podcastTitle] = 0

        try TranscriptStore.shared.saveTranscript(
          srtContent: srtContent,
          episodeTitle: job.episodeTitle,
          podcastTitle: job.podcastTitle,
          source: "yapServer"
        )
      }

      // MARK: Completion (shared)
      if isCurrentRun() { activeJobs[job.id]?.status = .completed }
      logger.notice("Transcript completed in \(Int(Date().timeIntervalSince(startedAt)), privacy: .public)s: \(job.episodeTitle, privacy: .public)")

      try? await Task.sleep(for: .seconds(3))
      if isCurrentRun() { activeJobs.removeValue(forKey: job.id) }

    } catch is CancellationError {
      if isCurrentRun() { activeJobs.removeValue(forKey: job.id) }
      logger.notice("Transcript cancelled after \(Int(Date().timeIntervalSince(startedAt)), privacy: .public)s: \(job.episodeTitle, privacy: .public)")
    } catch {
      let message = Self.describeFailure(error, engine: engine)
      if isCurrentRun() { activeJobs[job.id]?.status = .failed(error: message) }
      logger.error("Transcript failed for \(job.episodeTitle, privacy: .public) [\(engine.rawValue, privacy: .public)]: \(error.localizedDescription, privacy: .public)")
      if engine == .yapServer {
        yapConsecutiveFailures[job.podcastTitle, default: 0] += 1
      }
    }

    runningLanes[run] = nil
    if isCurrentRun() { processingTasks[job.id] = nil }
    if processingTasks.isEmpty && pendingJobs.isEmpty {
      isProcessing = false
    }
    startProcessingIfNeeded()
  }

  /// Turns a thrown transcription error into a user-facing message with a
  /// recovery hint. Network errors are the common opaque case (especially for
  /// the Yap server path), so they get engine-specific guidance; everything
  /// else falls back to the error's own LocalizedError description, which our
  /// thrown NSErrors and YapError already populate with actionable text.
  static func describeFailure(_ error: Error, engine: TranscriptEngine) -> String {
    if let urlError = error as? URLError {
      switch urlError.code {
      case .notConnectedToInternet, .networkConnectionLost:
        return .appLocalized("No internet connection. Reconnect and retry.")
      case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
        return engine == .yapServer
          ? .appLocalized("Can't reach the Yap server. Make sure it's running and the URL is correct in Settings › Transcript › Yap Server.")
          : .appLocalized("Can't reach the server. Check your connection and retry.")
      case .timedOut:
        return .appLocalized("The request timed out. Retry — the server may be busy or the audio is long.")
      case .cancelled:
        return .appLocalized("The request was cancelled.")
      default:
        return String(format: .appLocalized("Network error: %@"), urlError.localizedDescription)
      }
    }
    return (error as? YapError)?.message ?? error.localizedDescription
  }
}
