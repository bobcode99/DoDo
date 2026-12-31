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
  /// Never set together with `currentEpisode`.
  var currentSong: QueuedSong?
  @ObservationIgnored var songPlayer: any SongPlayer = AppleMusicSongPlayer()
  @ObservationIgnored var songTask: Task<Void, Never>?
  var currentTime: TimeInterval = 0
  var duration: TimeInterval = 0
  var playbackRate: Float = 1.0
  var volume: Float = 1.0

  var currentCaption: String = ""
  var captionSegments: [CaptionSegment] = []

  /// Of the current episode, in order. Empty while loading and when it has none.
  var chapters: [EpisodeChapter] = []
  var chapterLoadTask: Task<Void, Never>?

  var queue: [QueueItem] = [] {
    didSet { upNextDidChange() }
  }
  var hasRestoredLastEpisode: Bool = false
  let maxQueueSize = 50

  /// Shown for whichever is loaded: the episode and its show, or the song and its artist.
  var nowPlayingItem: QueueItem? { currentSong.map(QueueItem.song) ?? currentEpisode.map(QueueItem.episode) }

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
  private var hasJumped = false
  @ObservationIgnored var musicToSkip: [MusicDetectionService.TimeRange] = []
  @ObservationIgnored var musicSearchTask: Task<Void, Never>?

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

  /// The downloaded copy of `episode`, if it's still on disk.
  func downloadedFileURL(for episode: PlaybackEpisode) -> URL? {
    guard case .downloaded(let localPath) = DownloadManager.shared
      .getDownloadState(episodeTitle: episode.title, podcastTitle: episode.podcastTitle),
      FileManager.default.fileExists(atPath: localPath)
    else { return nil }
    return URL(fileURLWithPath: localPath)
  }

  /// The download when there is one, else `requested`, else the episode's feed URL.
  func playableURL(for episode: PlaybackEpisode, requested: String) -> URL? {
    if let local = downloadedFileURL(for: episode) { return local }
    if let url = URL(string: requested),
      !url.isFileURL || FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    {
      return url
    }
    return URL(string: episode.audioURL)
  }

  /// Leaves the stream for the episode's finished download, whose times are
  /// exact and which needs no network. A nil `time` goes on from here. False
  /// when there is nothing to switch to.
  @discardableResult
  func switchToDownload(at time: TimeInterval? = nil) -> Bool {
    guard currentSong == nil, let episode = currentEpisode,
      (player?.currentItem?.asset as? AVURLAsset)?.url.isFileURL == false,
      let file = downloadedFileURL(for: episode)
    else { return false }
    let (rate, length, loadedAt) = (playbackRate, duration, episodeLoadedAt)
    let lag = hasJumped ? Self.streamLag(of: file, duration: duration) : 0
    // Not 0, which would skip the show's intro.
    let start = max(time ?? currentTime - lag, 0.01)
    logger.info("Moving from the stream to the download at \(Int(start))s")
    guard isPlaying else {
      // Play loads what fits when there is no player.
      cleanup()
      currentTime = start
      return true
    }
    load(
      episode: episode, audioURL: episode.audioURL, startTime: start,
      imageURL: episode.imageURL, useDefaultSpeed: false)
    // Still the same episode, so what was known about it stays.
    (playbackRate, duration, episodeLoadedAt) = (rate, length, loadedAt)
    player?.rate = rate
    return true
  }

  /// How far a stream can play behind the time it gives after a jump. In an MP3
  /// of varying bitrate the player goes by the header's table, which counts in
  /// 256ths of the file. "Xing" marks those; a constant bitrate has "Info" there.
  static func streamLag(of file: URL, duration: TimeInterval) -> TimeInterval {
    let head = (try? Data(contentsOf: file, options: .mappedIfSafe))?.prefix(1_000_000)
    return head?.firstRange(of: Data("Xing".utf8)) == nil ? 0 : duration / 256
  }

  var isOffline: Bool {
    let monitor = NetworkMonitor.shared
    return monitor.hasReceivedFirstUpdate && !monitor.isConnected
  }

  func refuseOfflinePlayback(ofTitle title: String) {
    let message = String(
      localized: "Can't reach the internet right now. Download \"\(title)\" while you're on Wi-Fi to listen offline.")
    logger.warning(
      "Refusing playback: NWPathMonitor reports offline and no local copy for \(title)")
    NotificationCenter.default.post(
      name: .audioPlaybackUnavailable,
      object: nil,
      userInfo: ["message": message, "episodeTitle": title])
  }

  /// Plays `episode`. A nil `startTime` means the saved position, or 0 once
  /// completed, and toggles play/pause on the episode already loaded. An
  /// explicit one moves there and plays.
  func play(
    episode: PlaybackEpisode, audioURL: String, startTime: TimeInterval? = nil,
    imageURL: String? = nil
  ) {
    if currentEpisode?.id == episode.id {
      if let startTime {
        if player != nil {
          // The long-pause rewind would move an exact spot.
          pausedAt = nil
          if !isPlaying { resume() }
          seek(to: startTime)
          return
        }
      } else {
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
    }

    load(episode: episode, audioURL: audioURL, startTime: startTime, imageURL: imageURL)
  }

  /// For a command that only ever means "play": a playing episode is left alone.
  func ensurePlaying(_ episode: PlaybackEpisode) {
    guard currentEpisode?.id != episode.id || !isPlaying else { return }
    play(episode: episode, audioURL: episode.audioURL, imageURL: episode.imageURL)
  }

  /// Puts `episode` in the player, replacing what's there, and starts it.
  func load(
    episode: PlaybackEpisode, audioURL: String, startTime: TimeInterval? = nil,
    imageURL: String? = nil, useDefaultSpeed: Bool? = nil
  ) {
    playbackStateGeneration &+= 1

    let episode = PlaybackStateCoordinator.shared?.withFeedURL(episode) ?? episode
    guard let url = playableURL(for: episode, requested: audioURL) else { return }
    if !url.isFileURL, isOffline {
      refuseOfflinePlayback(ofTitle: episode.title)
      return
    }

    // The outgoing episode's last few seconds aren't saved yet.
    if isPlaying, currentEpisode?.id != episode.id {
      postPlaybackPositionUpdate(forceSync: true)
    }
    let start = startTime ?? PlaybackStateCoordinator.savedPlaybackPosition(
      podcastTitle: episode.podcastTitle, episodeTitle: episode.title)

    // A song paused long ago gave its audio up; another app may have it now.
    let isAfterSong = currentSong != nil && isPlaying
    leaveSong()
    cancelItemTasks()
    if currentEpisode?.id != episode.id { chapters = [] }
    endedSleepTimer = nil

    activateAudioSession(afterSong: isAfterSong)

    if let episodeDuration = episode.duration, episodeDuration > 0 {
      duration = TimeInterval(episodeDuration)
    } else {
      duration = 0
    }
    currentTime = max(start, 0)

    let overrides = PlaybackStateCoordinator.shared?
      .playbackOverrides(forPodcastTitle: episode.podcastTitle) ?? .none
    currentOverrides = overrides

    if useDefaultSpeed ?? (start == 0) {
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
    findMusicToSkip(in: url)

    let effectiveStart = start > 0 ? start : overrides.skipIntro
    hasJumped = effectiveStart > 0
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
    if currentSong != nil {
      songPlayer.pause()
      isPlaying = false
      return
    }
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
    // A song that ended with nothing after it leaves nothing loaded.
    guard nowPlayingItem != nil else {
      playUpNext()
      return
    }
    playbackStateGeneration &+= 1
    let missedInFade = takeUpEndedSleepTimer()
    if currentSong != nil {
      resumeSong()
      return
    }
    switchToDownload()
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
      load(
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
    leaveSong()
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
    if currentSong != nil {
      let target = duration > 0 ? min(max(time, 0), duration) : max(time, 0)
      songPlayer.time = target
      currentTime = target
      return
    }
    guard player != nil else {
      let cap = pendingSeekCap
      currentTime = cap > 0 ? min(max(time, 0), cap) : max(time, 0)
      recordSeek()
      return
    }
    if switchToDownload(at: time) {
      recordSeek()
      return
    }
    keepMusic(at: time)
    let beforeTime = currentTime
    logger.info("seek(to:) requested target=\(String(format: "%.3f", time))s currentBefore=\(String(format: "%.3f", beforeTime))s")
    let cmTime = CMTime(seconds: time, preferredTimescale: 600)
    // Saved before the player gets there: a widget intent returns, and reloads
    // the widget, long before the seek lands.
    currentTime = max(time, 0)
    recordSeek()
    // Use zero tolerance so the playhead lands exactly at the requested time.
    // Without this, AVPlayer defaults to kCMTimePositiveInfinity tolerances and
    // may snap to a nearby keyframe — causing transcript taps to jump to the
    // wrong timestamp.
    hasJumped = true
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
        self.markNowPlayingPosition()
      }
    }
  }

  private func recordSeek() {
    markNowPlayingPosition()
    savePlaybackState()
    postPlaybackPositionUpdate(forceSync: true)
    updateWidgetPlaybackData(positionDate: pausedPositionDate, reload: true)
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
    musicSearchTask?.cancel()
    musicSearchTask = nil
    seeksInFlight = 0
  }
}
