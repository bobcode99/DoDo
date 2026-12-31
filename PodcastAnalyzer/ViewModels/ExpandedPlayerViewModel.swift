//
//  ExpandedPlayerViewModel.swift
//  PodcastAnalyzer
//
//  ViewModel for expanded player view - supports Apple Podcasts style UI
//

import SwiftUI
import Observation
import SwiftData
import OSLog

private let logger = Logger(subsystem: "com.podcast.analyzer", category: "ExpandedPlayerViewModel")

@MainActor
@Observable
final class ExpandedPlayerViewModel {
  // Stored properties that require SwiftData lookups
  var isStarred: Bool = false
  var isCompleted: Bool = false
  var podcastModel: PodcastInfoModel?

  // Observable singletons — NOT @ObservationIgnored so SwiftUI can observe through them
  private let audioManager = AudioManager.shared
  private let downloadManager = DownloadManager.shared

  @ObservationIgnored
  private var shareTask: Task<Void, Never>?

  @ObservationIgnored
  private var modelContext: ModelContext?

  @ObservationIgnored
  private var lastObservedEpisodeId: String?

  // MARK: - Computed Properties (delegating to @Observable singletons)

  var isPlaying: Bool { audioManager.isPlaying }
  var currentEpisode: PlaybackEpisode? { audioManager.currentEpisode }
  /// A song has no speed, transcript or episode page; its artist stands in for the show.
  var currentSong: QueuedSong? { audioManager.currentSong }
  var isSong: Bool { currentSong != nil }
  var episodeTitle: String { audioManager.nowPlayingItem?.title ?? "" }
  var podcastTitle: String { audioManager.nowPlayingItem?.subtitle ?? "" }
  var currentTime: TimeInterval { audioManager.currentTime }
  /// Player duration, falling back to the episode's declared length so the
  /// scrubber has a real scale before the AVPlayer exists (restored episodes
  /// have a saved position but no player until the first play).
  var duration: TimeInterval {
    if audioManager.duration > 0 { return audioManager.duration }
    return TimeInterval(audioManager.currentEpisode?.duration ?? 0)
  }
  var playbackSpeed: Float { audioManager.playbackRate }
  var sleepTimerOption: SleepTimerOption {
    get { audioManager.sleepTimerOption }
    set { audioManager.setSleepTimer(newValue) }
  }
  var sleepTimerRemaining: TimeInterval { audioManager.sleepTimerRemaining }
  var queue: [QueueItem] { audioManager.queue }
  var chapters: [EpisodeChapter] { audioManager.chapters }

  var imageURL: URL? {
    guard let urlString = audioManager.nowPlayingItem?.imageURL else { return nil }
    return URL(string: urlString)
  }

  var episodeDate: Date? { audioManager.currentEpisode?.pubDate }

  var downloadState: DownloadState {
    guard let episode = audioManager.currentEpisode else { return .notDownloaded }
    return downloadManager.getDownloadState(
      episodeTitle: episode.title,
      podcastTitle: episode.podcastTitle
    )
  }

  /// The feed's own entry, or what the queue knows for a show that isn't stored.
  func episodeInfo(for episode: PlaybackEpisode) -> PodcastEpisodeInfo {
    let show = podcastModel?.title == episode.podcastTitle ? podcastModel : nil
    return show?.episode(titled: episode.title) ?? PodcastEpisodeInfo(
      title: episode.title,
      podcastEpisodeDescription: episode.episodeDescription,
      pubDate: episode.pubDate,
      audioURL: episode.audioURL,
      imageURL: episode.imageURL,
      duration: episode.duration,
      guid: episode.guid
    )
  }

  init() {
    // Load episode-specific state on init
    checkEpisodeChange()
  }

  /// `init` has already recorded the current episode, so `checkEpisodeChange()`
  /// would find nothing new here and leave the star flag and show unloaded.
  func setModelContext(_ context: ModelContext) {
    self.modelContext = context
    loadEpisodeState()
    loadPodcastModel()
  }

  /// Check if the current episode changed and reload stored state if needed.
  /// Called from setModelContext and can be called from view's onChange.
  func checkEpisodeChange() {
    let currentId = audioManager.currentEpisode?.id
    guard currentId != lastObservedEpisodeId else { return }
    lastObservedEpisodeId = currentId
    loadEpisodeState()
    loadPodcastModel()
  }

  // MARK: - SwiftData Loading

  private func loadEpisodeState() {
    guard let context = modelContext, let episode = audioManager.currentEpisode else { return }

    let episodeKey = EpisodeKeyUtils.makeKey(podcastTitle: episode.podcastTitle, episodeTitle: episode.title)

    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == episodeKey }
    )

    do {
      if let model = try context.fetch(descriptor).first {
        isStarred = model.isStarred
        isCompleted = model.isCompleted
      } else {
        isStarred = false
        isCompleted = false
      }
    } catch {
      logger.error("Failed to load episode state: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func loadPodcastModel() {
    guard let context = modelContext else { return }
    guard let podcastName = audioManager.currentEpisode?.podcastTitle else {
      podcastModel = nil
      return
    }

    let descriptor = FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.title == podcastName }
    )

    do {
      podcastModel = try context.fetch(descriptor).first
    } catch {
      logger.error("Failed to load podcast model: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func getOrCreateEpisodeModel() -> EpisodeDownloadModel? {
    guard let context = modelContext, let episode = audioManager.currentEpisode else { return nil }

    let episodeKey = EpisodeKeyUtils.makeKey(podcastTitle: episode.podcastTitle, episodeTitle: episode.title)

    let descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.id == episodeKey }
    )

    do {
      if let existing = try context.fetch(descriptor).first {
        return existing
      } else {
        // Create new model
        let model = EpisodeDownloadModel(
          episodeTitle: episode.title,
          podcastTitle: episode.podcastTitle,
          audioURL: episode.audioURL,
          imageURL: episode.imageURL,
          pubDate: episode.pubDate
        )
        context.insert(model)
        try context.save()
        return model
      }
    } catch {
      logger.error("Failed to get/create episode model: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  // MARK: - Computed Properties

  /// Whether duration is still loading (not yet available from player)
  var isDurationLoading: Bool {
    duration <= 0
  }

  // MARK: - Playback Actions

  func togglePlayPause() {
    if isPlaying {
      audioManager.pause()
    } else {
      audioManager.resume()
    }
  }

  func skipForward() {
    audioManager.skipForward()
  }

  func skipBackward() {
    audioManager.skipBackward()
  }

  func playNextInQueue() {
    audioManager.playNextInQueue()
  }

  func seekToProgress(_ progress: Double) {
    let newTime = progress * duration
    audioManager.seek(to: newTime)
  }

  func play(chapter: EpisodeChapter) {
    audioManager.play(chapter: chapter)
  }

  func setPlaybackSpeed(_ speed: Float) {
    audioManager.setPlaybackRate(speed)
  }

  /// The preset the playback rate matches, so the speed menu can show it as selected.
  var selectedSpeed: Float? {
    get { Formatters.playbackSpeeds.first { abs($0 - playbackSpeed) < 0.01 } }
    set { if let newValue { setPlaybackSpeed(newValue) } }
  }

  // MARK: - Episode Actions

  func toggleStar() {
    isStarred.toggle()

    // Persist to SwiftData
    guard let model = getOrCreateEpisodeModel() else { return }
    LibraryEpisodeActions.setStarred(isStarred, on: model)
  }

  func togglePlayed() {
    isCompleted.toggle()

    // Persist to SwiftData
    guard let model = getOrCreateEpisodeModel() else { return }
    LibraryEpisodeActions.setPlayed(isCompleted, on: model)
  }

  // MARK: - Sleep Timer

  var isSleepTimerActive: Bool {
    audioManager.isSleepTimerActive
  }

  var sleepTimerRemainingFormatted: String {
    audioManager.sleepTimerRemainingFormatted
  }

  func shareEpisode() {
    guard let episode = audioManager.currentEpisode else { return }
    shareTask?.cancel()
    shareTask = EpisodeSharing.share(title: episode.title, guid: episode.guid, audioURL: episode.audioURL)
  }

  // MARK: - Download Actions

  var audioURL: String? {
    audioManager.currentEpisode?.audioURL
  }

  /// Feed language of the show behind the current episode; it picks the
  /// transcript language when a download finishes.
  var podcastLanguage: String {
    guard let language = podcastModel?.feedLanguage, !language.isEmpty else { return "en" }
    return language
  }

  func startDownload() {
    guard let episode = audioManager.currentEpisode else { return }
    // Create a PodcastEpisodeInfo to pass to download manager
    let episodeInfo = PodcastEpisodeInfo(
      title: episode.title,
      podcastEpisodeDescription: episode.episodeDescription,
      pubDate: episode.pubDate,
      audioURL: episode.audioURL,
      imageURL: episode.imageURL,
      duration: episode.duration,
      guid: episode.guid
    )
    downloadManager.downloadEpisode(
      episode: episodeInfo,
      podcastTitle: episode.podcastTitle,
      language: podcastLanguage
    )
  }

  func cancelDownload() {
    guard let episode = audioManager.currentEpisode else { return }
    downloadManager.cancelDownload(
      episodeTitle: episode.title,
      podcastTitle: episode.podcastTitle
    )
  }

  func deleteDownload() {
    guard let episode = audioManager.currentEpisode else { return }
    downloadManager.deleteDownload(
      episodeTitle: episode.title,
      podcastTitle: episode.podcastTitle
    )
  }

  // MARK: - Queue Actions

  @discardableResult
  func skipToQueueItem(at index: Int) -> Bool {
    audioManager.skipToQueueItem(at: index)
  }

  func removeFromQueue(at index: Int) {
    audioManager.removeFromQueue(at: index)
  }

  func removeFromQueue(atOffsets offsets: IndexSet) {
    for index in offsets.sorted(by: >) { removeFromQueue(at: index) }
  }

  func moveInQueue(from source: IndexSet, to destination: Int) {
    audioManager.moveInQueue(from: source, to: destination)
  }

  /// Clean up resources. Call this from onDisappear.
  func cleanup() {
    shareTask?.cancel()
    shareTask = nil
  }
}
