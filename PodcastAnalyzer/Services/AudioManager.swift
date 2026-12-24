import AVFoundation
import CoreFoundation
import Foundation
import NowPlaying
import OSLog
import WidgetKit

#if os(iOS)
import UIKit
#else
import AppKit
#endif

extension Notification.Name {
  static let playbackPositionDidUpdate = Notification.Name("playbackPositionDidUpdate")
  static let audioPlaybackUnavailable = Notification.Name("audioPlaybackUnavailable")
  static let queueLimitReached = Notification.Name("queueLimitReached")
}

struct PlaybackPositionUpdate: Sendable {
  let episodeTitle: String
  let podcastTitle: String
  let position: TimeInterval
  let duration: TimeInterval
  let audioURL: String
  var forceSync: Bool = false
}

@MainActor @Observable
class AudioManager: NSObject {
  static let shared = AudioManager()

  var player: AVPlayer?
  var isPlaying: Bool = false {
    didSet { if isPlaying != oldValue { updateWidgetPlaybackData() } }
  }
  var currentEpisode: PlaybackEpisode?
  var currentTime: TimeInterval = 0
  var duration: TimeInterval = 0
  var playbackRate: Float = 1.0
  var volume: Float = 1.0

  var currentCaption: String = ""
  var captionSegments: [CaptionSegment] = []

  /// Of the current episode, in order. Empty while loading and when it has none.
  var chapters: [EpisodeChapter] = []
  var chapterLoadTask: Task<Void, Never>?

  var queue: [PlaybackEpisode] = [] {
    didSet { upNextDidChange() }
  }
  var hasRestoredLastEpisode: Bool = false
  let maxQueueSize = 50

  var queueHasRoom: Bool { queue.count < maxQueueSize }

  var autoPlayCandidates: [PlaybackEpisode] = [] {
    didSet {
      upNextDidChange()
      Self.saveAutoPlayCandidates(autoPlayCandidates)
    }
  }

  #if os(iOS)
  /// Held while nothing is audible but playback should resume: an episode
  /// ending and the next one starting, or a stream stalled on the network.
  /// Without audio, the background audio mode alone won't keep us running.
  var playbackBackgroundTask: UIBackgroundTaskIdentifier = .invalid
  #endif

  var falseEndRetryEpisodeId: String?
  var feedRefreshRetryEpisodeId: String?

  var sleepTimerOption: SleepTimerOption = .off
  var sleepTimerRemaining: TimeInterval = 0
  var sleepTimerTask: Task<Void, Never>?
  /// The timer that last paused playback, until playback starts again.
  @ObservationIgnored var endedSleepTimer: (option: SleepTimerOption, date: Date)?

  var wasPlayingBeforeInterruption: Bool = false

  /// The player wants to play but is waiting on data: a stream starting, or a
  /// stall. Now Playing shows a loading state instead of a moving clock.
  var isBuffering = false
  @ObservationIgnored var timeControlObservation: NSKeyValueObservation?

  var suppressTimeObserverUntilSeekLands = false
  /// The time observer can report the new position before the seek completes.
  @ObservationIgnored var seeksInFlight = 0

  var playbackStateGeneration: UInt64 = 0

  private(set) var episodeLoadedAt = Date.distantPast

  @ObservationIgnored var mediaSession: MediaSession<AudioManager>?
  var nowPlayingElapsed: TimeInterval = 0
  var nowPlayingTimestamp = Date.now
  private(set) var nowPlayingArtworkURL: String?

  var pausedAt: Date? {
    get { UserDefaults.standard.object(forKey: Keys.pausedAt) as? Date }
    set { UserDefaults.standard.set(newValue, forKey: Keys.pausedAt) }
  }

  var lastWidgetAudioURL: String?
  var lastWidgetIsPlaying: Bool?

  var timeObserver: Any?
  var interruptionTask: Task<Void, Never>?
  var resumptionTask: Task<Void, Never>?
  var interruptionResumeTask: Task<Void, Never>?
  var routeChangeTask: Task<Void, Never>?
  var mediaServicesResetTask: Task<Void, Never>?
  var playerEndedTask: Task<Void, Never>?
  var playerStalledTask: Task<Void, Never>?
  var playerFailedTask: Task<Void, Never>?

  var currentOverrides: PodcastPlaybackOverrides = .none

  static let nearEndTolerance: TimeInterval = 180
  static let nearEndMinimumPlayed: TimeInterval = 60
  var durationLoadTask: Task<Void, Never>?
  let logger = Logger(subsystem: "com.podcast.analyzer", category: "AudioManager")

  static let episodeKeyDelimiter = "\u{1F}"

  static let srtRegex: NSRegularExpression? = {
    let entryPattern =
      #"(?:^|\n)(\d+)\n(\d{2}:\d{2}:\d{2}[,\.]\d{3})\s*-->\s*(\d{2}:\d{2}:\d{2}[,\.]\d{3})\n"#
    return try? NSRegularExpression(pattern: entryPattern, options: [])
  }()

  enum Keys {
    static let lastEpisodeTitle = "lastEpisodeTitle"
    static let lastPodcastTitle = "lastPodcastTitle"
    static let lastPlaybackTime = "lastPlaybackTime"
    static let lastDuration = "lastDuration"
    static let lastAudioURL = "lastAudioURL"
    static let playbackRate = "playbackRate"
    static let lastImageURL = "lastImageURL"
    static let defaultPlaybackSpeed = "defaultPlaybackSpeed"
    static let autoPlayNextEpisode = "autoPlayNextEpisode"
    static let lastEpisodeDescription = "lastEpisodeDescription"
    static let lastEpisodePubDate = "lastEpisodePubDate"
    static let lastEpisodeGuid = "lastEpisodeGuid"
    static let pausedAt = "lastPausedAt"
    static let autoPlayCandidates = "autoPlayCandidates"
  }

  override private init() {
    super.init()
    // The backing storage, not the property: @Observable routes even an init
    // assignment through didSet, whose watch push reads `shared` while it is
    // still being created — a launch crash on iOS.
    _autoPlayCandidates = Self.loadAutoPlayCandidates()
    setupAudioSession()
    setupInterruptionObserver()
    loadPlaybackRate()
    resetStaleWidgetPlayState()
  }

  private func resolvePlaybackURL(for episode: PlaybackEpisode, requested initialURL: URL) -> URL? {
    if initialURL.isFileURL {
      return initialURL
    } else if case .downloaded(let localPath) = DownloadManager.shared
      .getDownloadState(episodeTitle: episode.title, podcastTitle: episode.podcastTitle),
      FileManager.default.fileExists(atPath: localPath)
    {
      logger.info("Using downloaded copy for \(episode.title)")
      return URL(fileURLWithPath: localPath)
    } else {
      let monitor = NetworkMonitor.shared
      if monitor.hasReceivedFirstUpdate && !monitor.isConnected {
        let message = String(
          localized: "Can't reach the internet right now. Download \"\(episode.title)\" while you're on Wi-Fi to listen offline.")
        logger.warning(
          "Refusing playback: NWPathMonitor reports offline and no local copy for \(episode.title)")
        NotificationCenter.default.post(
          name: .audioPlaybackUnavailable,
          object: nil,
          userInfo: ["message": message, "episodeTitle": episode.title])
        return nil
      }
      return initialURL
    }
  }

  func play(
    episode: PlaybackEpisode, audioURL: String, startTime: TimeInterval = 0,
    imageURL: String? = nil, useDefaultSpeed: Bool = false
  ) {
    guard let initialURL = URL(string: audioURL) else { return }

    if currentEpisode?.id == episode.id, player != nil {
      if isPlaying {
        pause()
      } else {
        if PlaybackStateCoordinator.shared?.isCompleted(episodeId: episode.id) == true,
          currentTime > 0
        {
          logger.info("Restarting completed episode \(episode.title, privacy: .public) from the beginning")
          seek(to: 0)
        }
        resume()
      }
      return
    }

    playbackStateGeneration &+= 1

    guard let url = resolvePlaybackURL(for: episode, requested: initialURL) else { return }

    cancelItemTasks()
    if currentEpisode?.id != episode.id { chapters = [] }
    endedSleepTimer = nil

    activateAudioSession()

    if let episodeDuration = episode.duration, episodeDuration > 0 {
      duration = TimeInterval(episodeDuration)
    } else {
      duration = 0
    }
    currentTime = startTime > 0 ? startTime : 0

    let overrides = PlaybackStateCoordinator.shared?
      .playbackOverrides(forPodcastTitle: episode.podcastTitle) ?? .none
    currentOverrides = overrides

    if useDefaultSpeed {
      let defaultSpeed = UserDefaults.standard.float(forKey: Keys.defaultPlaybackSpeed)
      if overrides.speed > 0 {
        playbackRate = overrides.speed
      } else if defaultSpeed > 0 {
        playbackRate = defaultSpeed
        UserDefaults.standard.set(defaultSpeed, forKey: Keys.playbackRate)
      }
    } else if overrides.speed > 0 {
      playbackRate = overrides.speed
    }

    // Precise timing makes VBR MP3 durations and seeks exact (caption sync,
    // resume position, the 30s played threshold). Local files only: on a stream
    // it can mean reading far into the file before playback starts.
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: url.isFileURL])
    let playerItem = AVPlayerItem(asset: asset)
    // ponytail: 10 min ≈ 10 MB of podcast audio — enough to ride out a tunnel.
    playerItem.preferredForwardBufferDuration = 600
    if let player {
      // Swap the item instead of building a new player. Tearing the old one
      // down left a moment with no player at all, and in the background iOS
      // can deactivate the session in that gap — so after an episode ended the
      // next one never started, most often when it had to buffer from the
      // network first ("Failed to activate audio session" in the log).
      player.replaceCurrentItem(with: playerItem)
    } else {
      player = AVPlayer(playerItem: playerItem)
      setupTimeObserver()
      observeBuffering()
    }
    player?.volume = volume
    currentEpisode = episode
    episodeLoadedAt = Date()
    pausedAt = nil

    nowPlayingArtworkURL = imageURL ?? episode.imageURL
    markNowPlayingPosition()
    claimNowPlaying(toSystem: true)

    loadRealDuration(from: asset)
    loadChapters(for: episode, from: asset)

    let effectiveStart = startTime > 0 ? startTime : overrides.skipIntro
    if effectiveStart > 0 {
      currentTime = effectiveStart
      player?.seek(
        to: CMTime(seconds: effectiveStart, preferredTimescale: 600),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
    }

    setupPlayerObservers(playerItem: playerItem)

    player?.play()
    player?.rate = playbackRate
    isPlaying = true

    savePlaybackState(imageURL: imageURL ?? episode.imageURL)
    loadCaptions(episode: episode)
    updateWidgetPlaybackData()
  }

  func pause() {
    playbackStateGeneration &+= 1
    // The user's pause outranks a pending interruption resume.
    wasPlayingBeforeInterruption = false
    player?.pause()
    if isPlaying { pausedAt = Date() }
    isPlaying = false
    markNowPlayingPosition()
    savePlaybackState()
    postPlaybackPositionUpdate(forceSync: true)
    updateWidgetPlaybackData()
  }

  nonisolated static func resumeRewind(afterPause pause: TimeInterval) -> TimeInterval {
    switch pause {
    case ..<60: 0
    case ..<3600: 5
    case ..<86_400: 15
    default: 30
    }
  }

  func resume() {
    playbackStateGeneration &+= 1
    let missedInFade = takeUpEndedSleepTimer()
    if let pausedAt {
      self.pausedAt = nil
      let rewind = max(Self.resumeRewind(afterPause: Date().timeIntervalSince(pausedAt)), missedInFade)
      if rewind > 0, currentTime > 0 {
        logger.info("Resuming after a pause — rewinding \(Int(rewind))s")
        let target = max(currentTime - rewind, 0)
        if player == nil { currentTime = target } else { seek(to: target) }
      }
    }
    if player == nil, let episode = currentEpisode {
      play(
        episode: episode,
        audioURL: episode.audioURL,
        startTime: currentTime,
        imageURL: episode.imageURL,
        useDefaultSpeed: false
      )
      return
    }

    activateAudioSession()
    claimNowPlaying(toSystem: true)
    wasPlayingBeforeInterruption = false

    // If the player is parked at the end of the item, AVPlayer.play() is a
    // no-op. Seek to zero first so Replay actually starts over.
    if let item = player?.currentItem {
      let itemTime = item.currentTime().seconds
      let itemDuration = item.duration.seconds
      if itemTime.isFinite, itemDuration.isFinite, itemDuration > 0,
        itemTime >= itemDuration - 0.5
      {
        player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = 0
      }
    }

    player?.play()
    player?.rate = playbackRate
    isPlaying = true
    markNowPlayingPosition()
    savePlaybackState()
  }

  func stop() {
    playbackStateGeneration &+= 1
    cleanup()
    currentEpisode = nil
    currentTime = 0
    duration = 0
    isPlaying = false
    currentCaption = ""
    captionSegments = []
    chapters = []
    mediaSession = nil

    deactivateAudioSession()

    clearWidgetData()

    logger.info("Playback stopped and audio session deactivated")
  }

  func seek(to time: TimeInterval) {
    guard player != nil else {
      let cap = pendingSeekCap
      currentTime = cap > 0 ? min(max(time, 0), cap) : max(time, 0)
      markNowPlayingPosition()
      savePlaybackState()
      postPlaybackPositionUpdate(forceSync: true)
      return
    }
    let beforeTime = currentTime
    logger.info("seek(to:) requested target=\(String(format: "%.3f", time))s currentBefore=\(String(format: "%.3f", beforeTime))s")
    let cmTime = CMTime(seconds: time, preferredTimescale: 600)
    // Use zero tolerance so the playhead lands exactly at the requested time.
    // Without this, AVPlayer defaults to kCMTimePositiveInfinity tolerances and
    // may snap to a nearby keyframe — causing transcript taps to jump to the
    // wrong timestamp.
    seeksInFlight += 1
    player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
      Task { @MainActor in
        guard let self else { return }
        self.seeksInFlight = max(self.seeksInFlight - 1, 0)
        let landed = self.player?.currentTime().seconds ?? .nan
        let target = String(format: "%.3f", time)
        let landedText = String(format: "%.3f", landed)
        let drift = String(format: "%.3f", landed - time)
        self.logger.info("seek(to:) completion target=\(target)s landed=\(landedText)s drift=\(drift)s finished=\(finished)")
        self.currentTime = time
        self.markNowPlayingPosition()
        self.savePlaybackState()
        self.postPlaybackPositionUpdate(forceSync: true)
        // A paused episode has no periodic write, so the widget's skip buttons
        // would otherwise reload onto the old position.
        self.updateWidgetPlaybackData(positionDate: self.pausedPositionDate)
      }
    }
  }

  var skipForwardInterval: TimeInterval {
    let saved = UserDefaults.standard.integer(forKey: "skipForwardInterval")
    return TimeInterval(saved > 0 ? saved : 30)
  }

  var skipBackwardInterval: TimeInterval {
    let saved = UserDefaults.standard.integer(forKey: "skipBackwardInterval")
    return TimeInterval(saved > 0 ? saved : 15)
  }

  private var pendingSeekCap: TimeInterval {
    duration > 0 ? duration : TimeInterval(currentEpisode?.duration ?? 0)
  }

  func skipForward(seconds: TimeInterval? = nil) {
    let interval = seconds ?? skipForwardInterval
    let cap = pendingSeekCap
    let newTime = cap > 0 ? min(currentTime + interval, cap) : currentTime + interval
    seek(to: newTime)
  }

  func skipBackward(seconds: TimeInterval? = nil) {
    let interval = seconds ?? skipBackwardInterval
    let newTime = max(currentTime - interval, 0)
    seek(to: newTime)
  }

  func setPlaybackRate(_ rate: Float) {
    playbackRate = rate
    player?.rate = isPlaying ? rate : 0
    UserDefaults.standard.set(rate, forKey: Keys.playbackRate)
    markNowPlayingPosition()
    logger.info("Playback rate set to \(rate)x")
  }

  func setVolume(_ vol: Float) {
    volume = max(0, min(1, vol))
    player?.volume = volume
  }

  func cleanup() {
    if let observer = timeObserver {
      player?.removeTimeObserver(observer)
      timeObserver = nil
    }
    cancelItemTasks()
    timeControlObservation = nil
    isBuffering = false
    player?.pause()
    player = nil
  }

  private func cancelItemTasks() {
    interruptionResumeTask?.cancel()
    interruptionResumeTask = nil
    playerEndedTask?.cancel()
    playerEndedTask = nil
    playerStalledTask?.cancel()
    playerStalledTask = nil
    playerFailedTask?.cancel()
    playerFailedTask = nil
    durationLoadTask?.cancel()
    durationLoadTask = nil
    chapterLoadTask?.cancel()
    chapterLoadTask = nil
    seeksInFlight = 0
  }
}
