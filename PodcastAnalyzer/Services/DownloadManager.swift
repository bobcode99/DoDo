//
//  DownloadState.swift
//  PodcastAnalyzer
//
//  Created by Bob on 2025/12/17.
//

//
//  DownloadManager.swift
//  PodcastAnalyzer
//
//  Manages episode downloads with progress tracking
//

import Foundation
import Observation
import SwiftData
import OSLog
import Synchronization

#if DEBUG
private let signpostLog = OSLog(subsystem: "com.podcast.analyzer", category: "PointsOfInterest")
#endif

enum DownloadState: Codable, Equatable, Sendable {
  case notDownloaded
  case downloading(progress: Double)
  case finishing  // Download complete, processing file
  case downloaded(localPath: String)
  case failed(error: String)
}

// MARK: - Download Session Delegate

/// What the session reports, delivered to `DownloadManager` in order.
nonisolated enum DownloadEvent: Sendable {
  case progress(DownloadTaskInfo, Double)
  case finished(DownloadTaskInfo, file: URL, audioURL: URL?)
  case failed(DownloadTaskInfo, DownloadFailure, taskID: Int?)
  case cancelled(DownloadTaskInfo, taskID: Int)
  /// Everything the system held for a background launch has been delivered.
  case backgroundEventsDelivered
}

nonisolated enum DownloadFailure: Sendable {
  /// A string catalog key.
  case rejected(String)
  case notSaved(String)
  /// Already localized by the system.
  case system(String)
}

/// Handles URLSession delegate callbacks off the main actor. Everything it needs
/// is in the task itself, so it works for tasks started before a relaunch.
private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, Sendable {

  private let logger = Logger(subsystem: "com.podcast.analyzer", category: "DownloadDelegate")
  private let events: AsyncStream<DownloadEvent>.Continuation
  private let lastProgress = Mutex<[Int: (time: Date, progress: Double)]>([:])

  init(events: AsyncStream<DownloadEvent>.Continuation) {
    self.events = events
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    guard let info = DownloadTaskInfo(taskDescription: downloadTask.taskDescription) else { return }

    // Reject non-audio payloads before they reach the library. A feed whose
    // enclosure 404s commonly returns an HTML error page with 200, which
    // URLSession happily "downloads" — storing it as .downloaded means the row
    // looks fine until playback silently fails much later.
    let fileSize = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64)
    let contentType = (downloadTask.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")
    if let reason = DownloadPayloadValidator.rejectionReason(
      fileSize: fileSize ?? 0, contentType: contentType
    ) {
      logger.error("Rejected download payload: \(reason, privacy: .public)")
      events.yield(.failed(info, .rejected(reason), taskID: downloadTask.taskIdentifier))
      return
    }

    // The system deletes `location` when this method returns, and may suspend
    // the app soon after, so the file is moved to its final place here.
    let audioURL = downloadTask.originalRequest?.url
    do {
      let file = try FileStorageManager.saveAudioFile(
        from: location, episodeTitle: info.episodeTitle, podcastTitle: info.podcastTitle,
        fileExtension: audioURL?.pathExtension ?? "")
      events.yield(.finished(info, file: file, audioURL: audioURL))
    } catch {
      logger.error("Download save failed: \(error.localizedDescription, privacy: .public)")
      let cause = if case FileStorageError.saveFailed(let underlying) = error { underlying } else { error }
      events.yield(.failed(info, .notSaved(cause.localizedDescription), taskID: downloadTask.taskIdentifier))
    }
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    guard totalBytesExpectedToWrite > 0,
          let info = DownloadTaskInfo(taskDescription: downloadTask.taskDescription)
    else { return }

    let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)

    // Throttle: URLSession reports every received chunk (potentially hundreds a
    // second), which would flood the main actor. Pass on one per 250 ms or 5%.
    let isDue = lastProgress.withLock { last in
      let now = Date()
      if let previous = last[downloadTask.taskIdentifier],
         now.timeIntervalSince(previous.time) < 0.25, abs(progress - previous.progress) < 0.05 {
        return false
      }
      last[downloadTask.taskIdentifier] = (now, progress)
      return true
    }
    if isDue { events.yield(.progress(info, progress)) }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    lastProgress.withLock { $0[task.taskIdentifier] = nil }
    guard let error, let info = DownloadTaskInfo(taskDescription: task.taskDescription) else { return }

    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
      logger.info("Download was cancelled")
      events.yield(.cancelled(info, taskID: task.taskIdentifier))
      return
    }

    logger.error("Download failed: \(error.localizedDescription, privacy: .public)")
    events.yield(.failed(info, .system(error.localizedDescription), taskID: task.taskIdentifier))
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    events.yield(.backgroundEventsDelivered)
  }
}

extension Notification.Name {
  /// A download the user asked for failed. `userInfo["message"]` says why.
  static let downloadFailed = Notification.Name("downloadFailed")
}

// MARK: - Download Manager

@MainActor
@Observable
final class DownloadManager {
  static let shared = DownloadManager()

  var downloadStates: [String: DownloadState] = [:] {
    didSet { TranscriptManager.shared.downloadStatesChanged(downloadStates) }
  }

  nonisolated static let sessionIdentifier = "com.podcast.analyzer.downloads"

  @ObservationIgnored
  private let urlSession: URLSession

  /// Transfers in flight, by episode key, including ones from before a relaunch.
  @ObservationIgnored
  private var tasks: [String: URLSessionDownloadTask] = [:]

  /// Episodes cancelled or deleted since their download was last asked for, so
  /// a transfer that had already finished doesn't bring them back.
  @ObservationIgnored
  private var cancelledKeys = Set<String>()

  @ObservationIgnored
  private var eventTask: Task<Void, Never>?

  @ObservationIgnored
  private var restoreTask: Task<Void, Never>?

  /// Work started by a finished download that a background launch must wait for.
  @ObservationIgnored
  private var followUpTasks: [Task<Void, Never>] = []

  @ObservationIgnored
  private var backgroundEvents = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

  @ObservationIgnored
  private let logger = Logger(subsystem: "com.podcast.analyzer", category: "DownloadManager")

  @ObservationIgnored
  var modelContainer: ModelContainer?

  func setModelContainer(_ container: ModelContainer) {
    self.modelContainer = container
  }

  // MARK: - Auto-delete played downloads

  /// Timestamp of the last played-episode sweep, to keep foreground churn low.
  @ObservationIgnored
  private var lastPlayedSweep: Date = .distantPast

  /// Removes auto-downloads that have left their show's policy window: past
  /// the newest N, or older than N days. Starred episodes and the one in the
  /// player stay, and manual downloads are never touched.
  func pruneAutoDownloads() {
    guard let container = modelContainer else { return }
    let context = container.mainContext
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.isAutoDownloaded && $0.localAudioPath != nil && !$0.isStarred }
    )
    guard let candidates = try? context.fetch(descriptor), !candidates.isEmpty else { return }
    let current = AudioManager.shared.currentEpisode

    var windows: [String: (policy: AutoDownloadPolicy, latestTitles: Set<String>)] = [:]
    var deleted = 0
    for model in candidates {
      let showTitle = model.podcastTitle
      if windows[showTitle] == nil {
        let showDescriptor = FetchDescriptor<PodcastInfoModel>(
          predicate: #Predicate { $0.title == showTitle && $0.isSubscribed }
        )
        let show = try? context.fetch(showDescriptor).first
        let policy = show?.autoDownloadPolicy ?? .allNew
        windows[showTitle] = (policy, show?.latestTitles(for: policy) ?? [])
      }
      // Only `.latest` and `.days` have a window. Off, all-new and unfollowed
      // shows keep what they have.
      guard let window = windows[showTitle] else { continue }
      switch window.policy {
      case .latest, .days: break
      case .useDefault, .off, .allNew: continue
      }
      guard !window.policy.covers(
              title: model.episodeTitle, pubDate: model.pubDate, latestTitles: window.latestTitles)
      else { continue }
      if let current, current.title == model.episodeTitle, current.podcastTitle == showTitle {
        continue
      }
      deleteDownload(episodeTitle: model.episodeTitle, podcastTitle: showTitle)
      deleted += 1
    }
    if deleted > 0 {
      logger.info("Pruned \(deleted, privacy: .public) auto-download(s) outside their window")
    }
  }

  /// Deletes downloads of episodes the user finished. Opt-in
  /// ("autoDeletePlayedEnabled", default off) and deliberately soft:
  ///   - runs on foreground/launch sweeps, never at the moment playback ends
  ///   - 24h grace after the last listen, so a just-finished episode can be
  ///     reopened or re-listened without re-downloading
  ///   - starred episodes and the episode loaded in the player are never touched
  ///   - only the audio file goes; the model row (history, position, transcript
  ///     source) stays, so the episode can always be re-downloaded
  func sweepPlayedDownloads() {
    pruneAutoDownloads()
    guard UserDefaults.standard.bool(forKey: "autoDeletePlayedEnabled") else { return }
    let now = Date()
    guard now.timeIntervalSince(lastPlayedSweep) > 3600 else { return }  // at most hourly
    guard let container = modelContainer else { return }
    lastPlayedSweep = now

    let context = container.mainContext
    // Cheap predicate for the indexed/simple fields; the date-grace and
    // current-episode checks run in memory on the (small) candidate set.
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.localAudioPath != nil && $0.isCompleted && !$0.isStarred }
    )
    guard let candidates = try? context.fetch(descriptor), !candidates.isEmpty else { return }

    let cutoff = now.addingTimeInterval(-24 * 3600)  // ponytail: fixed 24h grace; make it a setting if asked
    let current = AudioManager.shared.currentEpisode

    var deleted = 0
    for model in candidates {
      guard let lastPlayed = model.lastPlayedDate, lastPlayed < cutoff else { continue }
      if let current, current.title == model.episodeTitle, current.podcastTitle == model.podcastTitle {
        continue
      }
      deleteDownload(episodeTitle: model.episodeTitle, podcastTitle: model.podcastTitle)
      deleted += 1
    }
    if deleted > 0 {
      logger.info("Auto-deleted \(deleted, privacy: .public) played download(s)")
    }
  }

  /// Episode keys whose on-disk presence has already been checked.
  /// Prevents `getDownloadState` from repeating 7-extension disk scans on every call.
  @ObservationIgnored
  private var diskCheckedKeys = Set<String>()

  /// Non-observable storage for in-flight download progress (0.0–1.0).
  /// Updated by URLSession delegate on every throttled tick without triggering
  /// @Observable invalidation. ViewModels poll this on a timer for smooth UI updates.
  @ObservationIgnored
  var inFlightProgress: [String: Double] = [:]

  /// True when at least one download is actively transferring data.
  /// ViewModels use this to start/stop their progress-polling timers.
  var hasActiveDownloads: Bool { !inFlightProgress.isEmpty }

  @ObservationIgnored
  private var episodeCompletionObserverTask: Task<Void, Never>?

  private init() {
    // The session is created at launch, with the same identifier every time, so
    // the system can hand back transfers that outlived the last process.
    let (events, continuation) = AsyncStream.makeStream(of: DownloadEvent.self)
    let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
    config.isDiscretionary = false
    config.sessionSendsLaunchEvents = true
    urlSession = URLSession(
      configuration: config, delegate: DownloadSessionDelegate(events: continuation), delegateQueue: nil)
    try? FileStorageManager.prepareAudioDirectory()

    eventTask = Task { [weak self] in
      for await event in events {
        self?.handle(event)
      }
    }
    restoreTask = Task { [weak self] in
      await self?.restoreDownloads()
    }

    // The foreground/launch sweeps (see sweepPlayedDownloads) miss any episode
    // that completes during a long session that never backgrounds or
    // relaunches. Piggyback on the same notification every "mark played" path
    // (manual or automatic) already posts so a long-lived session still gets
    // swept once an hour has passed since the last sweep.
    episodeCompletionObserverTask = Task { [weak self] in
      for await _ in NotificationCenter.default.notifications(named: .episodeCompletionChanged) {
        self?.sweepPlayedDownloads()
      }
    }
  }

  func persistCompletedDownload(
    episodeTitle: String,
    podcastTitle: String,
    localPath: String,
    audioURL: String?
  ) {
    guard let container = modelContainer else { return }

    let context = container.mainContext
    let episodeKey = EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == episodeKey }
    )

    let model: EpisodeDownloadModel
    if let existingModel = try? context.fetch(descriptor).first {
      model = existingModel
    } else {
      let podcastDescriptor = FetchDescriptor<PodcastInfoModel>(
        predicate: #Predicate { $0.title == podcastTitle }
      )
      let podcast = try? context.fetch(podcastDescriptor).first
      let episode = podcast?.episode(titled: episodeTitle)
      model = EpisodeDownloadModel(
        episodeTitle: episodeTitle,
        podcastTitle: podcastTitle,
        audioURL: episode?.audioURL ?? audioURL ?? "",
        localAudioPath: localPath,
        downloadedDate: Date(),
        imageURL: episode?.imageURL ?? podcast?.imageURL,
        pubDate: episode?.pubDate
      )
      context.insert(model)
    }

    model.localAudioPath = localPath
    model.downloadedDate = Date()
    model.autoDownloadEnabled = false
    if model.audioURL.isEmpty, let audioURL {
      model.audioURL = audioURL
    }
    if let attrs = try? FileManager.default.attributesOfItem(atPath: localPath),
       let size = attrs[.size] as? Int64 {
      model.fileSize = size
    }

    context.saveOrLog()
  }

  // MARK: - State Restoration

  private func restoreDownloads() async {
    for case let task as URLSessionDownloadTask in await urlSession.allTasks
    where task.state == .running || task.state == .suspended {
      guard let info = DownloadTaskInfo(taskDescription: task.taskDescription) else {
        task.cancel()
        continue
      }
      let key = info.episodeKey
      if let known = tasks[key], known.taskIdentifier == task.taskIdentifier { continue }
      guard tasks[key] == nil, !cancelledKeys.contains(key) else {
        task.cancel()
        continue
      }
      tasks[key] = task
      task.resume()
      showProgress(task.progress.fractionCompleted, for: key)
    }
  }

  /// Returns once the finished downloads of a background launch are filed. The
  /// system may suspend the app as soon as this returns.
  func finishBackgroundEvents() async {
    for await _ in backgroundEvents.stream { break }
    // Cancelling the wait ends the stream for good.
    if Task.isCancelled {
      backgroundEvents = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }
    for task in followUpTasks {
      await task.value
    }
    followUpTasks = []
  }

  // MARK: - Session Events

  func handle(_ event: DownloadEvent) {
    switch event {
    case .progress(let info, let progress):
      guard !cancelledKeys.contains(info.episodeKey) else { return }
      showProgress(progress, for: info.episodeKey)

    case .finished(let info, let file, let audioURL):
      finishDownload(info, file: file, audioURL: audioURL)

    case .failed(let info, let failure, let taskID):
      let key = info.episodeKey
      if let current = tasks[key], current.taskIdentifier != taskID { return }
      tasks[key] = nil
      guard !cancelledKeys.contains(key) else { return }
      let reason = switch failure {
      case .rejected(let catalogKey): String.appLocalized(catalogKey)
      case .notSaved(let detail):
        String(format: .appLocalized("Couldn't save the download: %@"), detail)
      case .system(let message): message
      }
      fail(info, reason: reason)

    case .cancelled(let info, let taskID):
      // Our own cancels have already forgotten the task; this is the system's.
      let key = info.episodeKey
      guard tasks[key]?.taskIdentifier == taskID else { return }
      tasks[key] = nil
      inFlightProgress.removeValue(forKey: key)
      downloadStates[key] = .notDownloaded

    case .backgroundEventsDelivered:
      backgroundEvents.continuation.yield()
    }
  }

  private func showProgress(_ progress: Double, for key: String) {
    // Update non-observable progress storage only — avoids @Observable
    // invalidation that would trigger cascading view re-renders on every tick.
    switch downloadStates[key] {
    case .downloading:
      inFlightProgress[key] = progress
    case .finishing, .downloaded:
      break
    case nil, .notDownloaded, .failed:
      inFlightProgress[key] = progress
      downloadStates[key] = .downloading(progress: 0)
    }
  }

  private func fail(_ info: DownloadTaskInfo, reason: String) {
    inFlightProgress.removeValue(forKey: info.episodeKey)
    downloadStates[info.episodeKey] = .failed(error: reason)
    // Downloads the app started by itself fail quietly.
    guard info.requestedByUser else { return }
    NotificationCenter.default.post(
      name: .downloadFailed, object: nil,
      userInfo: ["message": "\(info.episodeTitle)\n\(reason)"])
  }

  private func finishDownload(_ info: DownloadTaskInfo, file: URL, audioURL: URL?) {
    let key = info.episodeKey
    let episodeTitle = info.episodeTitle
    let podcastTitle = info.podcastTitle
    tasks[key] = nil
    inFlightProgress.removeValue(forKey: key)

    guard !cancelledKeys.contains(key) else {
      try? FileStorageManager.deleteAudioFile(episodeTitle: episodeTitle, podcastTitle: podcastTitle)
      return
    }

    downloadStates[key] = .downloaded(localPath: file.path)
    persistCompletedDownload(
      episodeTitle: episodeTitle,
      podcastTitle: podcastTitle,
      localPath: file.path,
      audioURL: audioURL?.absoluteString
    )
    NotificationCenter.default.post(
      name: .episodeDownloadCompleted,
      object: nil,
      userInfo: [
        "episodeTitle": episodeTitle,
        "podcastTitle": podcastTitle,
        "localPath": file.path
      ]
    )
    logger.info("Download completed: \(episodeTitle, privacy: .public)")

    followUpTasks.append(Task {
      await AutoDownloadCoordinator.shared.removePending(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
      await fetchTranscript(info, localPath: file.path)
    })
  }

  /// Saves the feed's transcript if wanted, else leaves it to auto-transcription.
  private func fetchTranscript(_ info: DownloadTaskInfo, localPath: String) async {
    if let string = info.transcriptURL, let url = URL(string: string), let type = info.transcriptType,
       SubtitleSettingsManager.shared.autoDownloadTranscripts {
      do {
        _ = try await TranscriptDownloadService.shared.downloadTranscript(
          from: url, type: type, episodeTitle: info.episodeTitle, podcastTitle: info.podcastTitle)
        return
      } catch {
        logger.warning("Auto-download RSS transcript failed: \(error.localizedDescription, privacy: .public)")
      }
    }
    TranscriptManager.shared.autoTranscribeDownload(
      episodeTitle: info.episodeTitle,
      podcastTitle: info.podcastTitle,
      localPath: localPath,
      language: info.language
    )
  }

  // MARK: - Download Control

  /// `requestedByUser` is false for downloads the app starts by itself. One the
  /// user asked for is theirs to keep, even after an automatic attempt failed.
  func downloadEpisode(
    episode: PodcastEpisodeInfo, podcastTitle: String, language: String = "en", requestedByUser: Bool = true
  ) {
    let info = DownloadTaskInfo(
      podcastTitle: podcastTitle, episodeTitle: episode.title, language: language,
      transcriptURL: episode.transcriptURL, transcriptType: episode.transcriptType,
      requestedByUser: requestedByUser)
    let episodeKey = info.episodeKey
    cancelledKeys.remove(episodeKey)

    // Fast-path: skip if already in-flight or done
    switch downloadStates[episodeKey] {
    case .downloading, .finishing:
      logger.info("Download already in progress for: \(episode.title, privacy: .public)")
      return
    case .downloaded:
      return
    default:
      break
    }

    if requestedByUser { clearAutoDownloadMark(episodeKey: episodeKey) }

    guard let audioURLString = episode.audioURL,
          let url = URL(string: audioURLString)
    else {
      logger.error("Invalid audio URL for episode: \(episode.title, privacy: .public)")
      fail(info, reason: .appLocalized("This episode has no valid audio address."))
      return
    }

    // Check if already downloaded
    if let file = FileStorageManager.existingAudioFile(episodeTitle: episode.title, podcastTitle: podcastTitle) {
      downloadStates[episodeKey] = .downloaded(localPath: file.path)
      return
    }

    // Check available disk space before starting download (require at least 50 MB)
    do {
      let attrs = try FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
      if let freeSpace = attrs[.systemFreeSize] as? Int64,
         freeSpace < 50 * 1024 * 1024 {
        logger.warning("Insufficient disk space for download: \(freeSpace / 1_048_576, privacy: .public) MB free")
        fail(info, reason: .appLocalized("Not enough storage space. Free up at least 50 MB and try again."))
        return
      }
    } catch {
      logger.warning("Could not check disk space: \(error.localizedDescription, privacy: .public)")
      // Proceed anyway — disk space check is best-effort
    }

    inFlightProgress[episodeKey] = 0
    downloadStates[episodeKey] = .downloading(progress: 0)

    Task {
      // A transfer from before a relaunch must be known before starting one.
      await restoreTask?.value
      guard tasks[episodeKey] == nil, !cancelledKeys.contains(episodeKey) else { return }
      #if DEBUG
      os_signpost(.event, log: signpostLog, name: "DownloadManager.startDownload", "%{public}s", episode.title)
      #endif
      let task = urlSession.downloadTask(with: url)
      task.taskDescription = info.taskDescription
      tasks[episodeKey] = task
      task.resume()
      logger.info("Started download: \(episode.title, privacy: .public)")
    }
  }

  private func clearAutoDownloadMark(episodeKey: String) {
    guard let container = modelContainer else { return }
    let context = ModelContext(container)
    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == episodeKey && $0.isAutoDownloaded }
    )
    guard let model = try? context.fetch(descriptor).first else { return }
    model.isAutoDownloaded = false
    context.saveOrLog()
  }

  func cancelDownload(episodeTitle: String, podcastTitle: String) {
    let episodeKey = EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
    cancelledKeys.insert(episodeKey)
    tasks.removeValue(forKey: episodeKey)?.cancel()
    inFlightProgress.removeValue(forKey: episodeKey)
    downloadStates[episodeKey] = .notDownloaded
    // A transcript waiting on this download can no longer start.
    if TranscriptManager.shared.activeJobs[episodeKey]?.status == .waitingForDownload {
      TranscriptManager.shared.cancelJob(episodeTitle: episodeTitle, podcastTitle: podcastTitle)
    }
    logger.info("Cancelled download: \(episodeTitle, privacy: .public)")
  }

  /// Removes the audio file and the path stored for it.
  func deleteDownload(episodeTitle: String, podcastTitle: String) {
    let episodeKey = EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
    cancelledKeys.insert(episodeKey)
    tasks.removeValue(forKey: episodeKey)?.cancel()

    do {
      try FileStorageManager.deleteAudioFile(episodeTitle: episodeTitle, podcastTitle: podcastTitle)
    } catch {
      logger.error("Failed to delete download: \(error.localizedDescription, privacy: .public)")
      return
    }

    // Transcript is intentionally NOT deleted here: it's a cheap SwiftData
    // row independent of the audio file, and deleting it as a side effect
    // of freeing disk space would silently break transcript search for
    // episodes the auto-delete-played sweep cleans up on every app
    // foreground. Explicit transcript deletion goes through
    // TranscriptDownloadService.deleteTranscript / "Clear All Transcripts".
    if let context = modelContainer?.mainContext {
      let descriptor = FetchDescriptor<EpisodeDownloadModel>(
        predicate: #Predicate { $0.id == episodeKey }
      )
      if let model = try? context.fetch(descriptor).first {
        model.localAudioPath = nil
        model.downloadedDate = nil
        model.fileSize = 0
        context.saveOrLog()
      }
    }

    inFlightProgress.removeValue(forKey: episodeKey)
    downloadStates[episodeKey] = .notDownloaded
    // Reset disk-check cache so a future re-download can be discovered
    diskCheckedKeys.remove(episodeKey)
    logger.info("Deleted download: \(episodeTitle, privacy: .public)")
  }

  func getDownloadState(episodeTitle: String, podcastTitle: String) -> DownloadState {
    let episodeKey = EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle)

    // First-time disk check for this key (only once per key to avoid repeated I/O)
    if !diskCheckedKeys.contains(episodeKey) {
      diskCheckedKeys.insert(episodeKey)
      if let path = FileStorageManager.existingAudioFile(
        episodeTitle: episodeTitle, podcastTitle: podcastTitle)?.path
      {
        Task { @MainActor [weak self] in
          self?.downloadStates[episodeKey] = .downloaded(localPath: path)
        }
        return .downloaded(localPath: path)
      }
    }

    // Always read downloadStates first to establish the @Observable subscription.
    // This ensures any view calling this method re-renders on state transitions
    // (start / finish / fail) even when inFlightProgress is non-nil.
    let persistedState = downloadStates[episodeKey]

    // Return in-flight progress from the non-observable store so progress ticks
    // don't trigger cascading view re-renders (see inFlightProgress comments above).
    if let progress = inFlightProgress[episodeKey] {
      return .downloading(progress: progress)
    }

    guard let state = persistedState else {
      return .notDownloaded
    }

    // If state says downloaded, verify the file still exists on disk
    if case .downloaded(let path) = state {
      if !FileManager.default.fileExists(atPath: path) {
        logger.warning("Download record exists but file missing on disk: \(path, privacy: .public)")
        Task { @MainActor [weak self] in
          self?.downloadStates[episodeKey] = .notDownloaded
        }
        return .notDownloaded
      }
    }

    return state
  }

  func getLocalPath(episodeTitle: String, podcastTitle: String) -> String? {
    let state = getDownloadState(episodeTitle: episodeTitle, podcastTitle: podcastTitle)
    if case .downloaded(let path) = state {
      return path
    }
    return nil
  }
}
