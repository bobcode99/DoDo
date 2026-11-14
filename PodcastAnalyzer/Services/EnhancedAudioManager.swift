//
//  EnhancedAudioManager.swift
//  PodcastAnalyzer
//
//  Created by Bob on 2025/12/17.
//
// swiftlint:disable file_length

//
//  EnhancedAudioManager.swift
//  PodcastAnalyzer
//
//  Manages audio playback with background support, Now Playing info, and transcript tracking
//

import AVFoundation
import CoreFoundation
import Foundation
import MediaPlayer
import OSLog
import WidgetKit

#if os(iOS)
import UIKit
#else
import AppKit
#endif

// MARK: - Playback State Notification
extension Notification.Name {
  static let playbackPositionDidUpdate = Notification.Name("playbackPositionDidUpdate")
  /// Posted when the audio manager refuses to start playback. userInfo["message"]
  /// holds a user-facing string the UI should surface (toast/alert). Currently
  /// fires when a remote URL is requested with no network connection and no
  /// local copy is available.
  static let audioPlaybackUnavailable = Notification.Name("audioPlaybackUnavailable")
  /// Posted when an episode could not be queued because the queue is at
  /// `maxQueueSize`. userInfo["message"] holds a user-facing string. Without
  /// this the add silently did nothing, which reads as a broken menu item.
  static let queueLimitReached = Notification.Name("queueLimitReached")
}

struct PlaybackPositionUpdate: Sendable {
  let episodeTitle: String
  let podcastTitle: String
  let position: TimeInterval
  let duration: TimeInterval
  let audioURL: String  // Added: needed to create new models
  /// True for pause/seek/completion — moments that should reach other devices
  /// immediately rather than waiting for the next throttled iCloud push.
  var forceSync: Bool = false
}

// MARK: - Sleep Timer Options

enum SleepTimerOption: Equatable, CaseIterable {
  case off
  case endOfEpisode
  case minutes5
  case minutes10
  case minutes15
  case minutes30
  case minutes45
  case hour1

  var displayName: LocalizedStringResource {
    switch self {
    case .off: return "Off"
    case .endOfEpisode: return "End of Episode"
    case .minutes5: return "5 Minutes"
    case .minutes10: return "10 Minutes"
    case .minutes15: return "15 Minutes"
    case .minutes30: return "30 Minutes"
    case .minutes45: return "45 Minutes"
    case .hour1: return "1 Hour"
    }
  }

  var duration: TimeInterval? {
    switch self {
    case .off: return nil
    case .endOfEpisode: return nil  // Special case - handled separately
    case .minutes5: return 5 * 60
    case .minutes10: return 10 * 60
    case .minutes15: return 15 * 60
    case .minutes30: return 30 * 60
    case .minutes45: return 45 * 60
    case .hour1: return 60 * 60
    }
  }

  var systemImage: String {
    switch self {
    case .off: return "moon.zzz"
    case .endOfEpisode: return "stop.circle"
    default: return "timer"
    }
  }
}

// TODO: split remote-command/Now Playing, interruption handling and widget
// sync into their own files; until then this type and file exceed the limits.
@MainActor @Observable
// swiftlint:disable:next type_body_length
class EnhancedAudioManager: NSObject {
  static let shared = EnhancedAudioManager()

  var player: AVPlayer?
  // Every path that flips this (interruption, failure, natural end, resume)
  // must reach the widget, or its play/pause button shows the opposite state.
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

  // Queue management
  var queue: [PlaybackEpisode] = [] {
    didSet { pushUpNextToWatch() }
  }
  var hasRestoredLastEpisode: Bool = false
  private let maxQueueSize = 50

  /// Whether another episode would fit. Callers that add without the user
  /// asking (auto-add on sync) check this instead of letting the add fail,
  /// because the failure path raises an alert and a background sync has no
  /// business interrupting anyone.
  var queueHasRoom: Bool { queue.count < maxQueueSize }

  // Auto-play candidates (unplayed episodes that can be randomly selected)
  var autoPlayCandidates: [PlaybackEpisode] = [] {
    didSet {
      pushUpNextToWatch()
      Self.saveAutoPlayCandidates(autoPlayCandidates)
    }
  }

  /// Saved because only Home and Library build the candidates, and a widget
  /// play cold-launches the app in the background where neither ever loads —
  /// the episode then ended with nothing to play next. Descriptions are
  /// dropped to keep the saved list small; playback doesn't need them.
  static func saveAutoPlayCandidates(_ episodes: [PlaybackEpisode], to defaults: UserDefaults = .standard) {
    let trimmed = episodes.map { episode in
      var episode = episode
      episode.episodeDescription = nil
      return episode
    }
    defaults.set(try? JSONEncoder().encode(trimmed), forKey: Keys.autoPlayCandidates)
  }

  static func loadAutoPlayCandidates(from defaults: UserDefaults = .standard) -> [PlaybackEpisode] {
    guard let data = defaults.data(forKey: Keys.autoPlayCandidates) else { return [] }
    return (try? JSONDecoder().decode([PlaybackEpisode].self, from: data)) ?? []
  }

  /// The candidate to auto-play when an episode ends: the first that isn't the
  /// episode that just finished and hasn't been finished since the list was
  /// built (a saved list can be days old).
  static func nextAutoPlayEpisode(
    from candidates: [PlaybackEpisode],
    excluding currentID: String?,
    isCompleted: (PlaybackEpisode) -> Bool
  ) -> PlaybackEpisode? {
    candidates.first { $0.id != currentID && !isCompleted($0) }
  }

  /// The watch shows the same Up Next as Home: Play Next queue, then the
  /// scored suggestions. PhoneWatchSession drops repeats, so every mutation
  /// can call this.
  private func pushUpNextToWatch() {
    #if os(iOS)
    PhoneWatchSession.shared.pushUpNext(upNextEpisodes)
    #endif
  }

  /// Play Next queue, then the suggestions not already queued: Home's Up Next.
  var upNextEpisodes: [PlaybackEpisode] {
    let queuedIds = Set(queue.map(\.id))
    return queue + autoPlayCandidates.filter { !queuedIds.contains($0.id) }
  }

  // Sleep timer
  var sleepTimerOption: SleepTimerOption = .off
  var sleepTimerRemaining: TimeInterval = 0
  private var sleepTimerTask: Task<Void, Never>?

  // Audio interruption handling - track if we should resume after interruption ends
  private var wasPlayingBeforeInterruption: Bool = false

  // True between handlePlaybackEnded (no-next branch) and the seek-to-zero
  // completion. Stops the periodic time observer from overwriting the
  // currentTime we just reset to 0 with a stale player position.
  private var suppressTimeObserverUntilSeekLands = false

  // Generation token incremented on every user-initiated playback state change
  // (pause/play/stop/seek/play(...)). The delayed interruption-resume retry
  // captures the token at start and bails if it changed, so a manual pause
  // during the retry window can't be overridden by the resume retry firing.
  private var playbackStateGeneration: UInt64 = 0

  /// When the current episode was loaded; remote seeks just after are stale.
  private var episodeLoadedAt = Date.distantPast

  /// When the user paused the current episode, for the resume rewind. Persisted
  /// so a pause that outlives the process still rewinds on the next launch.
  private var pausedAt: Date? {
    get { UserDefaults.standard.object(forKey: Keys.pausedAt) as? Date }
    set { UserDefaults.standard.set(newValue, forKey: Keys.pausedAt) }
  }

  // Track last values pushed to widget to avoid burning WidgetKit reload budget
  private var lastWidgetAudioURL: String?
  private var lastWidgetIsPlaying: Bool?

  private var timeObserver: Any?
  // Task-based observers for Swift 6 concurrency
  private var interruptionTask: Task<Void, Never>?
  private var interruptionResumeTask: Task<Void, Never>?
  private var routeChangeTask: Task<Void, Never>?
  private var mediaServicesResetTask: Task<Void, Never>?
  private var playerEndedTask: Task<Void, Never>?
  private var playerStalledTask: Task<Void, Never>?
  private var playerFailedTask: Task<Void, Never>?

  /// Playback overrides for the show currently loaded. Refreshed on every
  /// `play`, so it always matches `currentEpisode`.
  private var currentOverrides: PodcastPlaybackOverrides = .none

  /// A failure this close to the end, after this much has played, is treated as
  /// a finished episode rather than an error — a corrupt tail is far more
  /// common than a genuine failure three minutes from the end.
  private static let nearEndTolerance: TimeInterval = 180
  private static let nearEndMinimumPlayed: TimeInterval = 60
  private var artworkFetchTask: Task<Void, Never>?
  private var durationLoadTask: Task<Void, Never>?
  private let logger = Logger(subsystem: "com.podcast.analyzer", category: "AudioManager")

  // Use Unit Separator (U+001F) as delimiter - same as EpisodeDownloadModel
  private static let episodeKeyDelimiter = "\u{1F}"

  // Pre-compiled SRT regex (compiled once, reused for every caption parse)
  private static let srtRegex: NSRegularExpression? = {
    let entryPattern =
      #"(?:^|\n)(\d+)\n(\d{2}:\d{2}:\d{2}[,\.]\d{3})\s*-->\s*(\d{2}:\d{2}:\d{2}[,\.]\d{3})\n"#
    return try? NSRegularExpression(pattern: entryPattern, options: [])
  }()

  private enum Keys {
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
    setupRemoteControls()
    setupInterruptionObserver()
    #if os(iOS)
    // Critical for remote commands on iOS!
    UIApplication.shared.beginReceivingRemoteControlEvents()
    #endif
    loadPlaybackRate()
    resetStaleWidgetPlayState()
  }

  /// A fresh process isn't playing. If the widget still says it is (the app was
  /// killed mid-episode), its Pause button would be backwards — show paused.
  private func resetStaleWidgetPlayState() {
    guard let data = WidgetDataManager.readPlaybackData(), data.isPlaying else { return }
    WidgetDataManager.writePlaybackData(WidgetPlaybackData(
      episodeTitle: data.episodeTitle,
      podcastTitle: data.podcastTitle,
      imageURL: data.imageURL,
      audioURL: data.audioURL,
      currentTime: data.currentTime,
      duration: data.duration,
      isPlaying: false,
      lastUpdated: data.lastUpdated
    ))
    WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
  }

  private func setupAudioSession() {
    #if os(iOS)
    do {
      try Self.configureSessionCategory()
      // Don't activate session here - only activate when actually playing
      logger.info("Audio session configured (will activate when playing)")
    } catch {
      logger.error("Audio session setup failed: \(error.localizedDescription, privacy: .public)")
    }
    #else
    // macOS doesn't require AVAudioSession configuration
    logger.info("Audio manager initialized for macOS")
    #endif
  }

  #if os(iOS)
  /// `.longFormAudio` tells iOS this is spoken-word playback, so it routes to
  /// the user's chosen AirPlay/Bluetooth output like Podcasts and Music do.
  private nonisolated static func configureSessionCategory() throws {
    try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
  }

  private static let sessionQueue = DispatchQueue(label: "com.podcast.analyzer.audiosession", qos: .userInitiated)
  #endif

  private func activateAudioSession() {
    #if os(iOS)
    // Off the main actor: setActive is a synchronous IPC round trip that can
    // block for hundreds of ms (Xcode's "AVAudioSession Hang Risk"). Serial
    // queue, not detached tasks, so stop()→play() can't land deactivate last.
    // AVPlayer activates the session itself if play() wins the race.
    Self.sessionQueue.async { [logger] in
      do {
        // Re-applied every time so a media-services reset (which wipes the
        // category) heals on the next play.
        try Self.configureSessionCategory()
        try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
        logger.info("Audio session activated")
      } catch {
        logger.error("Failed to activate audio session: \(error.localizedDescription, privacy: .public)")
      }
    }
    #endif
  }

  private func deactivateAudioSession() {
    #if os(iOS)
    Self.sessionQueue.async { [logger] in
      do {
        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        logger.info("Audio session deactivated - other apps can now play")
      } catch {
        logger.error("Failed to deactivate audio session: \(error.localizedDescription, privacy: .public)")
      }
    }
    #endif
  }

  private func setupInterruptionObserver() {
    #if os(iOS)
    // Use Task-based async sequence for Swift 6 concurrency
    interruptionTask = Task { @MainActor [weak self] in
      for await notification in NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification) {
        self?.handleAudioInterruption(notification)
      }
    }
    // Pause when the output route disappears (headphones unplugged, Bluetooth
    // device off) — otherwise AVPlayer keeps playing through the loudspeaker,
    // which is never what the user wants mid-commute.
    routeChangeTask = Task { @MainActor [weak self] in
      for await notification in NotificationCenter.default.notifications(named: AVAudioSession.routeChangeNotification) {
        guard let self,
              let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: reasonValue) == .oldDeviceUnavailable,
              self.isPlaying
        else { continue }
        self.logger.info("Audio route lost (device unplugged) — pausing")
        self.pause()
      }
    }
    // The media server crashed and restarted: every AVPlayer and the session
    // configuration are dead. Drop the player (keeping episode and position)
    // so the next play rebuilds it, instead of silently doing nothing.
    mediaServicesResetTask = Task { @MainActor [weak self] in
      for await _ in NotificationCenter.default.notifications(named: AVAudioSession.mediaServicesWereResetNotification) {
        guard let self else { return }
        self.logger.warning("Media services were reset — rebuilding player on next play")
        self.cleanup()
        self.isPlaying = false
        self.updateNowPlayingPlaybackRate()
      }
    }
    logger.info("Audio interruption observer configured")
    #endif
  }

private func handleAudioInterruption(_ notification: Notification) {
    #if os(iOS)
    guard let userInfo = notification.userInfo,
          let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: typeValue)
    else { return }

    logger.info("Handling audio interruption: type=\(type.rawValue, privacy: .public)")

    switch type {
    case .began:
        // A disconnected route (headphones out) arrives as an interruption with
        // no matching .ended; the route-change observer already pauses for it.
        if let reasonValue = userInfo[AVAudioSessionInterruptionReasonKey] as? UInt,
           AVAudioSession.InterruptionReason(rawValue: reasonValue) == .routeDisconnected {
            return
        }
        // 1. Mark our state BEFORE we call pause()
        wasPlayingBeforeInterruption = isPlaying

        if isPlaying {
            // We use a local pause here to stop the player
            // but we don't necessarily want to treat this as a "user-stop"
            player?.pause()
            pausedAt = Date()  // a long call earns the same rewind as a long pause
            isPlaying = false
            updateNowPlayingPlaybackRate()
            logger.info("Interruption began: Audio paused")
        }

    case .ended:
        // 2. Determine if we SHOULD resume
        // We check the system hint AND our manual flag
        var shouldResume = false
        if let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt {
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            if options.contains(.shouldResume) {
                shouldResume = true
            }
        }

        // Both: we were playing, and the system says resuming is appropriate.
        // Without the system hint (Siri, another media app took over) resuming
        // would blast audio over whatever the user switched to; without our
        // flag, an interruption while paused would start playback.
        let finalDecisionToResume = shouldResume && wasPlayingBeforeInterruption

        if finalDecisionToResume {
            // 3. Session reactivation happens in resume() → activateAudioSession().

            // 4. Delayed Resume with retry
            // Audio hardware needs a moment to switch back from the other app
            interruptionResumeTask?.cancel()
            interruptionResumeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.8))
                guard let self, !Task.isCancelled else { return }
                self.resume()
                self.wasPlayingBeforeInterruption = false
                // Snapshot the generation token AFTER our resume() so any
                // user-initiated pause/play during the 0.5s verification
                // window bumps the token and aborts the retry.
                let tokenAtRetryStart = self.playbackStateGeneration
                try? await Task.sleep(for: .seconds(0.5))
                guard !Task.isCancelled,
                      self.playbackStateGeneration == tokenAtRetryStart
                else {
                    self.logger.info(
                        "Interruption retry aborted: user changed playback state during window")
                    return
                }
                if !self.isPlaying, self.player?.rate == 0 {
                    self.logger.warning("Interruption resume failed, retrying once")
                    self.resume()
                } else {
                    self.logger.info("Interruption ended: Audio resumed successfully")
                }
            }
        } else {
            wasPlayingBeforeInterruption = false
        }

    @unknown default:
        break
    }
    #endif
}

  private func setupRemoteControls() {
    let commandCenter = MPRemoteCommandCenter.shared()

    // Remove any existing targets before adding to prevent handler accumulation
    commandCenter.playCommand.removeTarget(nil)
    commandCenter.pauseCommand.removeTarget(nil)
    commandCenter.skipForwardCommand.removeTarget(nil)
    commandCenter.skipBackwardCommand.removeTarget(nil)
    commandCenter.nextTrackCommand.removeTarget(nil)
    commandCenter.previousTrackCommand.removeTarget(nil)
    commandCenter.changePlaybackPositionCommand.removeTarget(nil)

    // Remote command handlers run on arbitrary queues, so dispatch to MainActor
    commandCenter.playCommand.isEnabled = true
    commandCenter.playCommand.addTarget { [weak self] _ in
      #if os(iOS)
      // A car head unit sends Play on connect. If another app's audio is
      // already playing, starting over it is not what the user asked for.
      if AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint {
        return .commandFailed
      }
      #endif
      Task { @MainActor in self?.resume() }
      return .success
    }

    commandCenter.pauseCommand.isEnabled = true
    commandCenter.pauseCommand.addTarget { [weak self] _ in
      Task { @MainActor in self?.pause() }
      return .success
    }

    commandCenter.skipForwardCommand.isEnabled = true
    commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: skipForwardInterval)]
    commandCenter.skipForwardCommand.addTarget { [weak self] _ in
      Task { @MainActor in self?.skipForward() }
      return .success
    }

    commandCenter.skipBackwardCommand.isEnabled = true
    commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipBackwardInterval)]
    commandCenter.skipBackwardCommand.addTarget { [weak self] _ in
      Task { @MainActor in self?.skipBackward() }
      return .success
    }

    // AirPods physical-button gestures:
    //   • Double-press / double-tap → nextTrackCommand
    //   • Triple-press / triple-tap → previousTrackCommand
    // iOS consumes these events and dispatches ONLY to the next/previous-track
    // handlers — they don't fall through to skipForward/skipBackward — so
    // without registering here, AirPods clicks silently do nothing. Route them
    // through our skip handlers so the gestures behave the same way as the
    // lock-screen skip buttons.
    commandCenter.nextTrackCommand.isEnabled = true
    commandCenter.nextTrackCommand.addTarget { [weak self] _ in
      Task { @MainActor in self?.skipForward() }
      return .success
    }

    commandCenter.previousTrackCommand.isEnabled = true
    commandCenter.previousTrackCommand.addTarget { [weak self] _ in
      Task { @MainActor in self?.skipBackward() }
      return .success
    }

    commandCenter.changePlaybackPositionCommand.isEnabled = true
    commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let event = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      let position = event.positionTime
      Task { @MainActor in
        guard let self else { return }
        // Car and Bluetooth head units replay their last known position just
        // after a track change — a seek meant for the previous episode.
        guard Date().timeIntervalSince(self.episodeLoadedAt) > 2 else {
          self.logger.info("Ignoring remote seek right after an episode change")
          return
        }
        self.seek(to: position)
      }
      return .success
    }
  }

  /// The URL to actually play. If the caller passed a remote URL but the episode
  /// is already downloaded, prefer the local file. Only block on "no network" if
  /// NWPathMonitor has actually reported back at least once and confirmed we're
  /// offline — otherwise the default `isConnected = false` would falsely refuse
  /// playback during the ~200ms window between NetworkMonitor init and the first
  /// path update. Nil after posting `.audioPlaybackUnavailable`.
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
        let message =
          "Can't reach the internet right now. Download \"\(episode.title)\" while you're on Wi-Fi to listen offline."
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

  // MARK: - Play
  func play(
    episode: PlaybackEpisode, audioURL: String, startTime: TimeInterval = 0,
    imageURL: String? = nil, useDefaultSpeed: Bool = false
  ) {
    guard let initialURL = URL(string: audioURL) else { return }

    if currentEpisode?.id == episode.id, player != nil {
      if isPlaying {
        pause()
      } else {
        // The loaded episode may have been marked played since it was paused,
        // in which case the playhead is still sitting where the user stopped
        // but the stored position was reset to 0. Resuming in place would
        // ignore that and continue mid-episode — "mark as played" would appear
        // to do nothing. Rewind first, so a played episode restarts.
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

    // Starting a new episode invalidates any pending interruption-resume retry
    // for the previous one.
    playbackStateGeneration &+= 1

    guard let url = resolvePlaybackURL(for: episode, requested: initialURL) else { return }

    cancelItemTasks()

    // Activate audio session now that we're about to play
    activateAudioSession()

    // Use cached duration from episode metadata if available
    // This provides immediate feedback instead of showing 0:00
    if let episodeDuration = episode.duration, episodeDuration > 0 {
      duration = TimeInterval(episodeDuration)
    } else {
      duration = 0
    }
    currentTime = startTime > 0 ? startTime : 0

    // Per-show playback overrides. A show the user has set to 1.5x should open
    // at 1.5x without disturbing the global default other shows use.
    let overrides = PlaybackStateCoordinator.shared?
      .playbackOverrides(forPodcastTitle: episode.podcastTitle) ?? .none
    currentOverrides = overrides

    // Apply default speed from settings for new episodes
    if useDefaultSpeed {
      let defaultSpeed = UserDefaults.standard.float(forKey: Keys.defaultPlaybackSpeed)
      if overrides.speed > 0 {
        // Deliberately not written back to Keys.playbackRate: a per-show speed
        // must not leak into the global default when the next show starts.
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
    }
    player?.volume = volume
    currentEpisode = episode
    episodeLoadedAt = Date()
    pausedAt = nil

    // Update Now Playing info with cached duration (will be refined when AVPlayer reports actual duration)
    updateNowPlayingInfo(imageURL: imageURL ?? episode.imageURL)

    // Replace the metadata-seeded duration with the real asset length ASAP,
    // before the first playing tick of the periodic observer lands.
    loadRealDuration(from: url)

    // Skip-intro applies only to a fresh start. Resuming mid-episode must land
    // where the user left off, even if that is inside the intro.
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

  // MARK: - Controls – always update Now Playing
  func pause() {
    playbackStateGeneration &+= 1
    player?.pause()
    if isPlaying { pausedAt = Date() }
    isPlaying = false
    updateNowPlayingPlaybackRate()
    savePlaybackState()
    postPlaybackPositionUpdate(forceSync: true)
    updateWidgetPlaybackData()
  }

  /// Seconds to step back when resuming after a pause, so the listener
  /// regains the thread. Nothing for short pauses.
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
    if let pausedAt {
      self.pausedAt = nil
      let rewind = Self.resumeRewind(afterPause: Date().timeIntervalSince(pausedAt))
      if rewind > 0, currentTime > 0 {
        logger.info("Resuming after a long pause — rewinding \(Int(rewind))s")
        let target = max(currentTime - rewind, 0)
        if player == nil { currentTime = target } else { seek(to: target) }
      }
    }
    // If we have a restored episode but no player, start playback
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

    // Ensure audio session is active when resuming
    activateAudioSession()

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
    updateNowPlayingPlaybackRate()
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
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil

    // Deactivate audio session so other apps can play
    deactivateAudioSession()

    // Clear widget data
    clearWidgetData()

    logger.info("Playback stopped and audio session deactivated")
  }

  func seek(to time: TimeInterval) {
    // No player yet (episode restored from saved state, not started): there's
    // no AVPlayerItem to seek. Move the pending start position instead —
    // resume()/play() use `currentTime` as their startTime — so skip and scrub
    // work before the first play tap instead of silently no-op'ing on nil.
    guard player != nil else {
      let cap = pendingSeekCap
      currentTime = cap > 0 ? min(max(time, 0), cap) : max(time, 0)
      updateNowPlayingCurrentTime()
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
    player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
      // Dispatch to main actor since completion handler runs on arbitrary queue
      Task { @MainActor in
        guard let self else { return }
        let landed = self.player?.currentTime().seconds ?? .nan
        let target = String(format: "%.3f", time)
        let landedText = String(format: "%.3f", landed)
        let drift = String(format: "%.3f", landed - time)
        self.logger.info("seek(to:) completion target=\(target)s landed=\(landedText)s drift=\(drift)s finished=\(finished)")
        // Update currentTime immediately so observers (e.g. TranscriptContentView
        // polling timer) see the seeked position rather than the stale value that
        // the periodic time observer hasn't flushed yet.
        self.currentTime = time
        self.updateNowPlayingCurrentTime()
        self.savePlaybackState()
        self.postPlaybackPositionUpdate(forceSync: true)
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

  /// Upper bound for a seek target. Before playback starts `duration` is 0
  /// (no loaded item), so fall back to the restored episode's known duration —
  /// otherwise skip-forward would clamp every target to 0.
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
    updateNowPlayingPlaybackRate()
    logger.info("Playback rate set to \(rate)x")
  }

  func setVolume(_ vol: Float) {
    volume = max(0, min(1, vol))
    player?.volume = volume
  }

  // MARK: - Queue Management

  /// Add an episode to the end of the queue
  private func onQueueChanged() {
    PlaybackStateCoordinator.shared?.saveQueue(queue)
    prefetchUpcomingQueue()
  }

  /// Download the next two queued episodes while on Wi-Fi, so the advance —
  /// often in the background, often off Wi-Fi by then — plays a local file
  /// instead of depending on the network. Never-attempted episodes only: a
  /// failed download isn't retried on every queue change.
  private func prefetchUpcomingQueue() {
    guard NetworkMonitor.shared.isOnWiFiOrEthernet, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
    for episode in queue.prefix(2) {
      let state = DownloadManager.shared.getDownloadState(
        episodeTitle: episode.title, podcastTitle: episode.podcastTitle)
      guard state == .notDownloaded else { continue }
      logger.info("Prefetching queued episode \(episode.title)")
      DownloadManager.shared.downloadEpisode(
        episode: PodcastEpisodeInfo(
          title: episode.title,
          podcastEpisodeDescription: episode.episodeDescription,
          pubDate: episode.pubDate,
          audioURL: episode.audioURL,
          imageURL: episode.imageURL,
          duration: episode.duration,
          guid: episode.guid
        ),
        podcastTitle: episode.podcastTitle
      )
    }
  }

  /// Returns false when the episode was not queued — already present, already
  /// playing, or the queue is full.
  @discardableResult
  func addToQueue(_ episode: PlaybackEpisode) -> Bool {
    // Don't add if already in queue or is current episode
    guard !queue.contains(where: { $0.id == episode.id }),
      currentEpisode?.id != episode.id
    else {
      logger.info("Episode already in queue or currently playing")
      return false
    }
    // Enforce queue size limit
    guard queue.count < maxQueueSize else {
      postQueueFull()
      return false
    }
    queue.append(episode)
    onQueueChanged()
    logger.info("Added to queue: \(episode.title) (\(self.queue.count)/\(self.maxQueueSize))")
    return true
  }

  private func postQueueFull() {
    logger.info("Queue is full (max \(self.maxQueueSize) episodes)")
    NotificationCenter.default.post(
      name: .queueLimitReached,
      object: nil,
      userInfo: [
        "message":
          "Your queue is full at \(maxQueueSize) episodes. Remove something from Up Next to add more."
      ]
    )
  }

  /// Add an episode to play next (first position in queue).
  /// Returns false when the episode was not queued.
  @discardableResult
  func playNext(_ episode: PlaybackEpisode) -> Bool {
    // Check if already in queue (will be moved, not added)
    let wasInQueue = queue.contains(where: { $0.id == episode.id })
    // Remove if already in queue
    queue.removeAll { $0.id == episode.id }
    // Don't add if currently playing
    guard currentEpisode?.id != episode.id else {
      logger.info("Episode is currently playing")
      return false
    }
    // Enforce queue size limit (only if adding new, not moving existing)
    if !wasInQueue && queue.count >= maxQueueSize {
      postQueueFull()
      return false
    }
    queue.insert(episode, at: 0)
    onQueueChanged()
    logger.info("Play next: \(episode.title) (\(self.queue.count)/\(self.maxQueueSize))")
    return true
  }

  /// Stop the loaded episode because the user just marked it played.
  ///
  /// Must be called *before* the model is marked: `pause()` force-writes the
  /// current position, and a position write against an already-completed
  /// episode below 90% is treated as a replay and clears the played flag —
  /// so marking played while listening would silently undo itself.
  func pauseIfCurrent(episodeId: String) {
    guard currentEpisode?.id == episodeId, isPlaying else { return }
    pause()
  }

  /// Remove an episode from the queue
  func removeFromQueue(_ episode: PlaybackEpisode) {
    queue.removeAll { $0.id == episode.id }
    onQueueChanged()
    logger.info("Removed from queue: \(episode.title)")
  }

  /// Remove episode at specific index
  func removeFromQueue(at index: Int) {
    guard index >= 0 && index < queue.count else { return }
    let episode = queue.remove(at: index)
    onQueueChanged()
    logger.info("Removed from queue at index \(index): \(episode.title)")
  }

  /// Move episode in queue
  func moveInQueue(from source: IndexSet, to destination: Int) {
    // Manual implementation of move since Array.move(fromOffsets:toOffset:) requires SwiftUI import
    var items = queue
    let sourceIndices = Array(source).sorted(by: >)

    // Remove items from source positions (in reverse to preserve indices)
    var movedItems: [PlaybackEpisode] = []
    for index in sourceIndices {
      movedItems.insert(items.remove(at: index), at: 0)
    }

    // Calculate adjusted destination
    let adjustedDestination = destination - source.filter { $0 < destination }.count

    // Insert at destination
    for (offset, item) in movedItems.enumerated() {
      items.insert(item, at: adjustedDestination + offset)
    }

    queue = items
    onQueueChanged()
  }

  /// Clear the entire queue
  func clearQueue() {
    queue.removeAll()
    onQueueChanged()
    logger.info("Queue cleared")
  }

  /// Update the list of auto-play candidates (unplayed episodes)
  func updateAutoPlayCandidates(_ episodes: [PlaybackEpisode]) {
    autoPlayCandidates = episodes
    logger.info("Updated auto-play candidates: \(episodes.count) episodes")
  }

  /// Add episodes to auto-play candidates (avoids duplicates)
  /// Caps the list at maxQueueSize to prevent unbounded memory growth
  func addToAutoPlayCandidates(_ episodes: [PlaybackEpisode]) {
    let existingIds = Set(autoPlayCandidates.map { $0.id })
    let newEpisodes = episodes.filter { !existingIds.contains($0.id) }
    autoPlayCandidates.append(contentsOf: newEpisodes)
    // Trim to max size to prevent unbounded memory growth
    if autoPlayCandidates.count > maxQueueSize {
      autoPlayCandidates = Array(autoPlayCandidates.suffix(maxQueueSize))
    }
    logger.info("Added \(newEpisodes.count) to auto-play candidates (total: \(self.autoPlayCandidates.count))")
  }

  /// Remove an episode from auto-play candidates (e.g., after fully played)
  func removeFromAutoPlayCandidates(_ episodeId: String) {
    autoPlayCandidates.removeAll { $0.id == episodeId }
  }

  /// Play the next episode in queue
  func playNextInQueue() {
    guard !queue.isEmpty else {
      logger.info("Queue is empty")
      return
    }

    let nextEpisode = queue.removeFirst()
    onQueueChanged()
    let savedPosition = PlaybackStateCoordinator.savedPlaybackPosition(
      podcastTitle: nextEpisode.podcastTitle,
      episodeTitle: nextEpisode.title
    )
    play(
      episode: nextEpisode,
      audioURL: nextEpisode.audioURL,
      startTime: savedPosition,
      imageURL: nextEpisode.imageURL,
      useDefaultSpeed: savedPosition == 0
    )
    logger.info("Playing next in queue: \(nextEpisode.title) at \(Int(savedPosition))s")
  }

  /// Skip to a specific episode in the queue
  func skipToQueueItem(at index: Int) {
    guard index >= 0 && index < queue.count else { return }

    // Remove all items before the selected one
    let episodesToRemove = Array(queue.prefix(index))
    queue.removeFirst(index)
    onQueueChanged()

    // Play the selected episode
    playNextInQueue()

    logger.info("Skipped \(episodesToRemove.count) episodes in queue")
  }

  // MARK: - Sleep Timer

  private static let sleepFadeDuration: TimeInterval = 10

  /// Set the sleep timer option
  func setSleepTimer(_ option: SleepTimerOption) {
    // Cancel existing timer
    sleepTimerTask?.cancel()
    sleepTimerTask = nil
    sleepTimerOption = option
    player?.volume = volume  // undo any fade in progress

    switch option {
    case .off:
      sleepTimerRemaining = 0
      logger.info("Sleep timer disabled")

    case .endOfEpisode:
      sleepTimerRemaining = 0  // Will be calculated dynamically
      logger.info("Sleep timer set to end of episode")

    default:
      if let timerDuration = option.duration {
        sleepTimerRemaining = timerDuration
        startSleepTimerCountdown()
        logger.info("Sleep timer set for \(timerDuration / 60) minutes")
      }
    }
  }

  /// Start the countdown timer
  private func startSleepTimerCountdown() {
    sleepTimerTask?.cancel()
    sleepTimerTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard let self else { return }
        // Exit loop if timer was turned off (e.g. triggerSleepTimer sets .off)
        guard self.sleepTimerOption != .off else { break }
        self.updateSleepTimer()
      }
    }
  }

  /// Update sleep timer countdown
  private func updateSleepTimer() {
    guard sleepTimerOption != .off else { return }

    if sleepTimerOption == .endOfEpisode {
      // No countdown for end of episode - handled in handlePlaybackEnded
      return
    }

    // Paused time doesn't count — the timer is about how much you listen.
    guard isPlaying else { return }

    if sleepTimerRemaining > 0 {
      sleepTimerRemaining -= 1
    }

    // Fade over the last 10 seconds instead of cutting off mid-sentence.
    if sleepTimerRemaining < Self.sleepFadeDuration {
      player?.volume = volume * Float(max(sleepTimerRemaining, 0) / Self.sleepFadeDuration)
    }

    if sleepTimerRemaining <= 0 {
      triggerSleepTimer()
    }
  }

  /// Trigger the sleep timer (pause playback)
  private func triggerSleepTimer() {
    logger.info("Sleep timer triggered - pausing playback")
    pause()
    player?.volume = volume
    sleepTimerTask?.cancel()
    sleepTimerTask = nil
    sleepTimerOption = .off
    sleepTimerRemaining = 0
  }

  /// Format remaining time for display
  var sleepTimerRemainingFormatted: String {
    guard sleepTimerRemaining > 0 else { return "" }
    let minutes = Int(sleepTimerRemaining) / 60
    let seconds = Int(sleepTimerRemaining) % 60
    if minutes > 0 {
      return String(format: "%d:%02d", minutes, seconds)
    } else {
      return String(format: "0:%02d", seconds)
    }
  }

  /// Check if sleep timer is active
  var isSleepTimerActive: Bool {
    sleepTimerOption != .off
  }

  /// Restore the last played episode on app launch (without playing)
  func restoreLastEpisode() {
    guard !hasRestoredLastEpisode else { return }
    hasRestoredLastEpisode = true

    // Restore persisted queue (the coordinator is created in App.init, before
    // any playback entry point can run).
    if let coordinator = PlaybackStateCoordinator.shared {
      queue = coordinator.restoreQueue()
    }

    guard let state = loadLastPlaybackState() else {
      logger.info("No previous playback state to restore")
      return
    }

    // Just set the current episode info without playing
    currentEpisode = state.episode
    currentTime = state.time
    duration = state.duration  // Restore saved duration for correct progress display

    // No player yet, so the periodic observer won't correct the duration until
    // the user presses play. Load the true asset length now so the scrubber and
    // the transcript length-mismatch banner are honest before playback starts.
    if let url = resolvePlayableURL(for: state.episode) {
      loadRealDuration(from: url)
    }

    logger.info("Restored last episode: \(state.episode.title) at \(state.time)s / \(state.duration)s")
  }

  /// The URL we'd actually play for an episode: the downloaded local file when
  /// present, otherwise the remote audio URL.
  private func resolvePlayableURL(for episode: PlaybackEpisode) -> URL? {
    if case .downloaded(let localPath) = DownloadManager.shared.getDownloadState(
      episodeTitle: episode.title, podcastTitle: episode.podcastTitle),
      FileManager.default.fileExists(atPath: localPath)
    {
      return URL(fileURLWithPath: localPath)
    }
    return URL(string: episode.audioURL)
  }

  /// Asynchronously loads the real asset duration and overwrites the
  /// metadata-seeded value. RSS `itunes:duration` is often rounded or wrong,
  /// and ad-stitched mp3s differ from the original, so the true file length
  /// keeps the scrubber and the transcript length-mismatch banner accurate.
  /// No-op when the asset can't report a finite duration (offline remote URL
  /// or an indefinite live stream).
  private func loadRealDuration(from url: URL) {
    durationLoadTask?.cancel()
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: url.isFileURL])
    durationLoadTask = Task { [weak self] in
      guard let loaded = try? await asset.load(.duration) else { return }
      let seconds = loaded.seconds
      guard seconds.isFinite, seconds > 0, !Task.isCancelled else { return }
      await MainActor.run {
        guard let self else { return }
        // Only overwrite when meaningfully different, to avoid scrubber jitter.
        guard abs(self.duration - seconds) > 1 else { return }
        self.duration = seconds
        self.updateNowPlayingDuration()
        self.savePlaybackState()
        self.updateWidgetPlaybackData()
      }
    }
  }

  // MARK: - Caption Management

  private func loadCaptions(episode: PlaybackEpisode) {
    guard let srtContent = TranscriptStore.shared.loadSRT(
      episodeTitle: episode.title, podcastTitle: episode.podcastTitle
    ) else { return }
    let segments = parseSRT(srtContent)
    captionSegments = segments
    logger.info("Loaded \(segments.count) caption segments")
  }

  private func parseSRT(_ srtContent: String) -> [CaptionSegment] {
    var segments: [CaptionSegment] = []

    // Normalize line endings
    let normalizedText = srtContent.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)

    // Use pre-compiled static regex for SRT parsing
    guard let regex = Self.srtRegex else {
      logger.error("SRT regex not available")
      return segments
    }

    let nsText = normalizedText as NSString
    let matches = regex.matches(
      in: normalizedText, options: [], range: NSRange(location: 0, length: nsText.length))

    for (index, match) in matches.enumerated() {
      guard match.numberOfRanges >= 4 else { continue }

      let startTimeRange = match.range(at: 2)
      let endTimeRange = match.range(at: 3)

      guard startTimeRange.location != NSNotFound,
        endTimeRange.location != NSNotFound
      else { continue }

      let startTimeStr = nsText.substring(with: startTimeRange)
      let endTimeStr = nsText.substring(with: endTimeRange)

      guard let startTime = parseTimeString(startTimeStr),
        let endTime = parseTimeString(endTimeStr)
      else { continue }

      // Find text: starts after this match, ends at next match or end of string
      let textStart = match.range.location + match.range.length
      let textEnd: Int
      if index + 1 < matches.count {
        textEnd = matches[index + 1].range.location
      } else {
        textEnd = nsText.length
      }

      guard textStart < textEnd else { continue }

      let textRange = NSRange(location: textStart, length: textEnd - textStart)
      let text = nsText.substring(with: textRange)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "\n", with: " ")

      guard !text.isEmpty else { continue }

      segments.append(
        CaptionSegment(
          startTime: startTime,
          endTime: endTime,
          text: text
        ))
    }

    return segments
  }

  private func parseTimeString(_ timeString: String) -> TimeInterval? {
    // Format: 00:00:10,500
    let components = timeString.replacingOccurrences(of: ",", with: ".").components(
      separatedBy: ":")
    guard components.count == 3 else { return nil }

    guard let hours = Double(components[0]),
      let minutes = Double(components[1]),
      let seconds = Double(components[2])
    else {
      return nil
    }

    return hours * 3600 + minutes * 60 + seconds
  }

  private func updateCurrentCaption() {
    guard !captionSegments.isEmpty else {
      if !currentCaption.isEmpty { currentCaption = "" }
      return
    }

    // Binary search for the caption segment at currentTime
    // captionSegments are sorted by startTime
    let time = currentTime
    var low = 0
    var high = captionSegments.count - 1
    var foundText = ""

    while low <= high {
      let mid = (low + high) / 2
      let segment = captionSegments[mid]

      if time < segment.startTime {
        high = mid - 1
      } else if time > segment.endTime {
        low = mid + 1
      } else {
        // time is within [startTime, endTime]
        foundText = segment.text
        break
      }
    }

    // Only write when value actually changed
    if currentCaption != foundText {
      currentCaption = foundText
    }
  }

  // MARK: - Now Playing Info

  private func updateNowPlayingInfo(imageURL: String? = nil) {
    guard let episode = currentEpisode else { return }

    var nowPlayingInfo = [String: Any]()
    nowPlayingInfo[MPMediaItemPropertyTitle] = episode.title
    nowPlayingInfo[MPMediaItemPropertyArtist] = episode.podcastTitle
    nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
    nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
    nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? playbackRate : 0.0
    // Tell the system this is a podcast — lock screen / Control Center will
    // prefer the skipForward/skipBackward 15/30s buttons over next/previous
    // arrows, even though we register all four for AirPods gesture routing.
    nowPlayingInfo[MPMediaItemPropertyMediaType] = MPMediaType.podcast.rawValue
    #if DEBUG && os(iOS)
    NowPlayingLaunchProbe.addEntityIdentifier(to: &nowPlayingInfo, podcastTitle: episode.podcastTitle)
    #endif

    MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo

    // Load artwork asynchronously using URLSession (not Data(contentsOf:))
    if let imageURLString = imageURL ?? episode.imageURL,
      let url = URL(string: imageURLString)
    {
      artworkFetchTask?.cancel()
      artworkFetchTask = Task.detached { [weak self] in
        do {
          let (data, _) = try await URLSession.shared.data(from: url)
          #if os(iOS)
          if let image = UIImage(data: data) {
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            await MainActor.run {
              var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
              info[MPMediaItemPropertyArtwork] = artwork
              MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
          }
          #else
          if let image = NSImage(data: data) {
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { size in
              let newImage = NSImage(size: size)
              newImage.lockFocus()
              image.draw(in: NSRect(origin: .zero, size: size))
              newImage.unlockFocus()
              return newImage
            }
            await MainActor.run {
              var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
              info[MPMediaItemPropertyArtwork] = artwork
              MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
          }
          #endif
        } catch {
          self?.logger.error("Failed to load artwork: \(error.localizedDescription, privacy: .public)")
        }
      }
    }
  }

  private func updateNowPlayingCurrentTime() {
    var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
    nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
  }

  private func updateNowPlayingDuration() {
    guard duration > 0 else { return }
    var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
    nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    logger.info("Updated Now Playing duration: \(Int(self.duration))s")
  }

  private func updateNowPlayingPlaybackRate() {
    var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
    nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? playbackRate : 0.0
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
  }

  // MARK: - Widget Data Updates

  /// Update widget with current playback state.
  /// Always writes fresh data to shared UserDefaults (for progress bar).
  /// Only reloads the WidgetKit timeline when episode or play/pause state changes
  /// to avoid exhausting WidgetKit's daily reload budget.
  private func updateWidgetPlaybackData() {
    guard let episode = currentEpisode else {
      logger.debug("Widget: no current episode — clearing widget data")
      WidgetDataManager.clearPlaybackData()
      if lastWidgetAudioURL != nil {
        WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
        lastWidgetAudioURL = nil
        lastWidgetIsPlaying = nil
      }
      return
    }

    let data = WidgetPlaybackData(
      episodeTitle: episode.title,
      podcastTitle: episode.podcastTitle,
      imageURL: episode.imageURL,
      audioURL: episode.audioURL,
      currentTime: currentTime,
      duration: duration,
      isPlaying: isPlaying,
      lastUpdated: Date()
    )

    // Always write data so progress bar stays current
    WidgetDataManager.writePlaybackData(data)
    #if os(iOS)
    // Same payload to the watch. It throttles itself — see PhoneWatchSession.
    PhoneWatchSession.shared.push(data)
    #endif
    logger.debug("Widget: wrote data — episode=\"\(episode.title)\" isPlaying=\(self.isPlaying) progress=\(String(format: "%.1f%%", data.progress * 100))")

    // Only trigger a timeline reload (expensive, budget-limited) when the
    // episode or play/pause state actually changed — not on every 5-second tick
    let episodeChanged = episode.audioURL != lastWidgetAudioURL
    let playStateChanged = isPlaying != lastWidgetIsPlaying
    if episodeChanged || playStateChanged {
      logger.info("Widget: reloading timeline — episodeChanged=\(episodeChanged) playStateChanged=\(playStateChanged) episode=\"\(episode.title)\"")
      WidgetDataManager.cacheArtworkIfNeeded(from: episode.imageURL)
      WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
      lastWidgetAudioURL = episode.audioURL
      lastWidgetIsPlaying = isPlaying
    }
  }

  /// Update widget to show paused state (preserves last episode info)
  private func clearWidgetData() {
    guard let episode = currentEpisode else {
      WidgetDataManager.clearPlaybackData()
      WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
      return
    }

    let data = WidgetPlaybackData(
      episodeTitle: episode.title,
      podcastTitle: episode.podcastTitle,
      imageURL: episode.imageURL,
      audioURL: episode.audioURL,
      currentTime: currentTime,
      duration: duration,
      isPlaying: false,
      lastUpdated: Date()
    )
    WidgetDataManager.writePlaybackData(data)
    #if os(iOS)
    PhoneWatchSession.shared.push(data)
    #endif
    WidgetCenter.shared.reloadTimelines(ofKind: "NowPlayingWidget")
  }

  // MARK: - State Persistence

  /// Forces an immediate iCloud sync of the current playback position instead
  /// of waiting for the next throttled push. Call when the app is about to
  /// background — otherwise a device backgrounded mid-throttle-window could
  /// leave another device's "continue listening" stale by up to 30s.
  func syncPlaybackProgressNow() {
    postPlaybackPositionUpdate(forceSync: true)
  }

  /// Posts a notification with current playback position for SwiftData persistence
  private func postPlaybackPositionUpdate(forceSync: Bool = false) {
    guard let episode = currentEpisode, duration > 0 else { return }

    let update = PlaybackPositionUpdate(
      episodeTitle: episode.title,
      podcastTitle: episode.podcastTitle,
      position: currentTime,
      duration: duration,
      audioURL: episode.audioURL,
      forceSync: forceSync
    )

    NotificationCenter.default.post(
      name: .playbackPositionDidUpdate,
      object: nil,
      userInfo: ["update": update]
    )
  }

  private func savePlaybackState(imageURL: String? = nil) {
    guard let episode = currentEpisode else { return }

    UserDefaults.standard.set(episode.title, forKey: Keys.lastEpisodeTitle)
    UserDefaults.standard.set(episode.podcastTitle, forKey: Keys.lastPodcastTitle)
    UserDefaults.standard.set(currentTime, forKey: Keys.lastPlaybackTime)
    // Don't overwrite a valid saved duration with 0 (AVPlayer may not have loaded yet)
    if duration > 0 {
      UserDefaults.standard.set(duration, forKey: Keys.lastDuration)
    }
    UserDefaults.standard.set(episode.audioURL, forKey: Keys.lastAudioURL)
    if let imageURL = imageURL {
      UserDefaults.standard.set(imageURL, forKey: Keys.lastImageURL)
    }
    if let desc = episode.episodeDescription {
      UserDefaults.standard.set(desc, forKey: Keys.lastEpisodeDescription)
    }
    if let pubDate = episode.pubDate {
      UserDefaults.standard.set(pubDate, forKey: Keys.lastEpisodePubDate)
    }
    if let guid = episode.guid {
      UserDefaults.standard.set(guid, forKey: Keys.lastEpisodeGuid)
    }

    logger.debug("Saved playback state: \(episode.title) at \(self.currentTime)s / \(self.duration)s")
  }

  func loadLastPlaybackState() -> (episode: PlaybackEpisode, time: TimeInterval, duration: TimeInterval, imageURL: String?)?
  {
    guard let title = UserDefaults.standard.string(forKey: Keys.lastEpisodeTitle),
      let podcastTitle = UserDefaults.standard.string(forKey: Keys.lastPodcastTitle),
      let audioURL = UserDefaults.standard.string(forKey: Keys.lastAudioURL)
    else {
      return nil
    }

    let time = UserDefaults.standard.double(forKey: Keys.lastPlaybackTime)
    let savedDuration = UserDefaults.standard.double(forKey: Keys.lastDuration)
    let imageURL = UserDefaults.standard.string(forKey: Keys.lastImageURL)

    let episodeDescription = UserDefaults.standard.string(forKey: Keys.lastEpisodeDescription)
    let pubDate = UserDefaults.standard.object(forKey: Keys.lastEpisodePubDate) as? Date
    let guid = UserDefaults.standard.string(forKey: Keys.lastEpisodeGuid)

    let episode = PlaybackEpisode(
      id: "\(podcastTitle)\(Self.episodeKeyDelimiter)\(title)",
      title: title,
      podcastTitle: podcastTitle,
      audioURL: audioURL,
      imageURL: imageURL,
      episodeDescription: episodeDescription,
      pubDate: pubDate,
      duration: savedDuration > 0 ? Int(savedDuration) : nil,
      guid: guid
    )

    return (episode, time, savedDuration, imageURL)
  }

  private func loadPlaybackRate() {
    let savedRate = UserDefaults.standard.float(forKey: Keys.playbackRate)
    playbackRate = savedRate > 0 ? savedRate : 1.0
  }

  func clearPlaybackState() {
    UserDefaults.standard.removeObject(forKey: Keys.lastEpisodeTitle)
    UserDefaults.standard.removeObject(forKey: Keys.lastPodcastTitle)
    UserDefaults.standard.removeObject(forKey: Keys.lastPlaybackTime)
    UserDefaults.standard.removeObject(forKey: Keys.lastDuration)
    UserDefaults.standard.removeObject(forKey: Keys.lastAudioURL)
    UserDefaults.standard.removeObject(forKey: Keys.lastImageURL)
    UserDefaults.standard.removeObject(forKey: Keys.lastEpisodeDescription)
    UserDefaults.standard.removeObject(forKey: Keys.lastEpisodePubDate)
    UserDefaults.standard.removeObject(forKey: Keys.lastEpisodeGuid)
  }

  // MARK: - Time Observer

  private func setupTimeObserver() {
    let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
    timeObserver = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
      // Synchronous on `.main`, not a Task hop: the player is reused across
      // episodes, and a hopped tick from the old item could land after the
      // swap and write the old episode's end time onto the new one.
      MainActor.assumeIsolated {
        guard let self = self else { return }

        let newTime = time.seconds

        // Duration updates can happen regardless of play state.
        if let newDuration = self.player?.currentItem?.duration.seconds,
          newDuration.isFinite, newDuration > 0
        {
          if self.duration != newDuration {
            self.duration = newDuration

            // Update Now Playing info whenever duration changes — covers both the
            // initial load (0 → real) and the RSS-metadata-vs-actual-file mismatch
            // case (e.g. 28 min metadata → 34 min actual due to ads).
            self.updateNowPlayingDuration()

            // Persist the corrected duration immediately so the next session
            // restores the accurate value rather than the stale RSS metadata.
            self.savePlaybackState()
            self.updateWidgetPlaybackData()
          }
        }

        // Skip currentTime/caption writes while paused. After
        // handlePlaybackEnded resets to 0 the periodic observer can still fire
        // once with the player's pre-reset time and clobber the 0.
        guard self.isPlaying, !self.suppressTimeObserverUntilSeekLands else { return }

        // Per-show skip-outro: end the episode early so the trailing promo
        // isn't sat through, while still marking it played and advancing the
        // queue exactly as a natural end would.
        let skipOutro = self.currentOverrides.skipOutro
        if skipOutro > 0, self.duration > 0, newTime >= self.duration - skipOutro {
          self.logger.info("Skip-outro reached, ending episode \(Int(skipOutro))s early")
          self.handlePlaybackEnded()
          return
        }

        // Throttle currentTime writes — only update when changed by >0.2s
        if abs(newTime - self.currentTime) > 0.2 {
          self.currentTime = newTime
        }

        // Update current caption
        self.updateCurrentCaption()

        // Update Now Playing time every second (at 0.25s interval, ~every 4th tick)
        if Int(newTime) != Int(newTime - 0.25) {
          self.updateNowPlayingCurrentTime()
        }

        // Auto-save every 5 seconds and post notification for SwiftData persistence
        let currentSecond = Int(newTime)
        let previousSecond = Int(newTime - 0.25)
        if currentSecond % 5 == 0 && currentSecond != previousSecond {
          self.savePlaybackState()
          self.postPlaybackPositionUpdate()
          self.updateWidgetPlaybackData()
        }
      }
    }
  }

  // MARK: - Player Observers

  private func setupPlayerObservers(playerItem: AVPlayerItem) {
    // Cancel any existing player observer tasks
    playerEndedTask?.cancel()
    playerStalledTask?.cancel()
    playerFailedTask?.cancel()

    // Observe playback end using Task-based async sequence
    playerEndedTask = Task { @MainActor [weak self, weak playerItem] in
      guard let playerItem else { return }
      for await _ in NotificationCenter.default.notifications(named: .AVPlayerItemDidPlayToEndTime, object: playerItem) {
        self?.handleItemDidPlayToEnd(playerItem)
      }
    }

    playerStalledTask = Task { @MainActor [weak self, weak playerItem] in
      guard let playerItem else { return }
      for await _ in NotificationCenter.default.notifications(named: .AVPlayerItemPlaybackStalled, object: playerItem) {
        self?.handlePlaybackStalled()
      }
    }

    // Observe hard failures. Without this an unplayable item just stops, with
    // no error, no advance, and no message — the episode appears to hang.
    playerFailedTask = Task { @MainActor [weak self, weak playerItem] in
      guard let playerItem else { return }
      for await notification in NotificationCenter.default.notifications(
        named: .AVPlayerItemFailedToPlayToEndTime, object: playerItem)
      {
        let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
        self?.handlePlaybackFailure(error: error)
      }
    }
  }

  // MARK: - Stalls and False Ends

  /// The network ran dry mid-stream. AVPlayer waits for data by itself, but in
  /// the background nothing audible keeps the app alive while it waits, and
  /// some stalls never resume on their own — so hold a task assertion and nudge
  /// the player until it is playing again.
  private func handlePlaybackStalled() {
    logger.warning("Playback stalled")
    guard isPlaying else { return }
    #if os(iOS)
    beginPlaybackBackgroundTask("PlaybackStalled")
    releasePlaybackBackgroundTaskOncePlaying()
    #endif
    player?.play()
    player?.rate = playbackRate
  }

  /// Episode whose premature end we already retried once.
  private var falseEndRetryEpisodeId: String?

  /// A dropped stream can post DidPlayToEndTime well before the real end.
  /// Treating that as finished would mark the episode played and skip to the
  /// next one, so retry from where it stopped first — once per episode, so a
  /// file that really is shorter than it claims still completes.
  /// Streams only: a downloaded file can't drop, and in a VBR MP3 the reported
  /// position can trail the precise duration, so the retry replayed its tail.
  private func handleItemDidPlayToEnd(_ item: AVPlayerItem) {
    let position = item.currentTime().seconds
    let length = item.duration.seconds
    let isStream = (item.asset as? AVURLAsset)?.url.isFileURL == false
    let endedEarly = isStream && isPlaying
      && length.isFinite && length > 0 && position.isFinite && position < length * 0.95
    if endedEarly, let episode = currentEpisode, falseEndRetryEpisodeId != episode.id {
      falseEndRetryEpisodeId = episode.id
      logger.warning("End reported at \(Int(position))s of \(Int(length))s — retrying from there")
      player?.seek(to: item.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
      player?.play()
      player?.rate = playbackRate
      return
    }
    handlePlaybackEnded()
  }

  // MARK: - Failure Recovery

  /// Episode we have already retried after refreshing its feed. One attempt per
  /// episode: a genuinely dead URL must not become a reload loop.
  private var lastRetriedEpisodeId: String?

  private func handlePlaybackFailure(error: Error?) {
    guard let episode = currentEpisode else { return }
    let nsError = error as NSError?
    logger.error(
      "Playback failed for \(episode.title, privacy: .public): \(error?.localizedDescription ?? "unknown", privacy: .public)")

    isPlaying = false

    // A file whose tail is corrupt fails within seconds of the end. Treating
    // that as an error strands the episode at 97% forever and never advances
    // the queue; treat it as finished instead.
    if duration > 0, currentTime >= Self.nearEndMinimumPlayed,
      currentTime + Self.nearEndTolerance >= duration
    {
      logger.info("Failure landed within \(Int(Self.nearEndTolerance))s of the end — completing instead")
      handlePlaybackEnded()
      return
    }

    // Feed authors re-point enclosure URLs after publishing, which leaves our
    // stored URL dead until the next sync. Refresh this podcast's feed once and
    // retry with whatever URL it advertises now.
    if nsError?.domain == NSURLErrorDomain,
      nsError?.code != NSURLErrorNotConnectedToInternet,
      lastRetriedEpisodeId != episode.id
    {
      lastRetriedEpisodeId = episode.id
      Task { @MainActor in await retryAfterFeedRefresh(episode: episode) }
      return
    }

    surfacePlaybackFailure(episode: episode, error: error)
  }

  /// Re-fetch the podcast feed and, if the episode now advertises a different
  /// enclosure URL, play that instead.
  private func retryAfterFeedRefresh(episode: PlaybackEpisode) async {
    logger.info("Refreshing feed for \(episode.podcastTitle, privacy: .public) before retrying playback")
    guard let rssUrl = PlaybackStateCoordinator.shared?.feedURL(forPodcastTitle: episode.podcastTitle),
      let refreshed = try? await PodcastRssService().fetchPodcast(from: rssUrl),
      let match = refreshed.episodes.first(where: { $0.title == episode.title }),
      let freshURL = match.audioURL,
      freshURL != episode.audioURL
    else {
      logger.info("Feed refresh produced no new URL for \(episode.title, privacy: .public)")
      surfacePlaybackFailure(episode: episode, error: nil)
      return
    }

    logger.info("Retrying \(episode.title, privacy: .public) with refreshed enclosure URL")
    let resumeAt = currentTime
    currentEpisode = nil  // force `play` past its same-episode early return
    play(episode: episode, audioURL: freshURL, startTime: resumeAt)
  }

  private func surfacePlaybackFailure(episode: PlaybackEpisode, error: Error?) {
    let message: String
    switch (error as NSError?)?.code {
    case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
      message = "Lost the connection while playing \"\(episode.title)\". Download it to listen offline."
    case NSURLErrorFileDoesNotExist, NSURLErrorResourceUnavailable, NSURLErrorBadServerResponse:
      message = "\"\(episode.title)\" is no longer available from this podcast's server."
    default:
      message = "Couldn't play \"\(episode.title)\". The audio may be corrupt or unavailable."
    }
    NotificationCenter.default.post(
      name: .audioPlaybackUnavailable,
      object: nil,
      userInfo: ["message": message, "episodeTitle": episode.title])
  }

  private func handlePlaybackEnded() {
    logger.notice("Playback ended: \(self.currentEpisode?.title ?? "-", privacy: .public) (coordinator \(PlaybackStateCoordinator.shared == nil ? "missing" : "ready", privacy: .public), \(self.autoPlayCandidates.count, privacy: .public) auto-play candidates, queue \(self.queue.count, privacy: .public))")

    // The completion write and the queue advance below happen exactly when iOS
    // is most willing to suspend us — audio just stopped, so the background
    // audio assertion that had been keeping the process alive is gone. Hold a
    // task assertion across the transition or the episode can be left unmarked
    // and the next one never starts.
    #if os(iOS)
    beginPlaybackBackgroundTask("PlaybackEnded")
    defer { releasePlaybackBackgroundTaskOncePlaying() }
    #endif

    isPlaying = false

    // Persist a final position == duration so PlaybackStateCoordinator flips
    // model.isCompleted = true and downstream views (EpisodeListView,
    // Library lists) re-render to the replay state. The periodic 5s save
    // alone can miss the actual end since the last tick may land seconds
    // before AVPlayerItemDidPlayToEndTime fires.
    if duration > 0 {
      currentTime = duration
      postPlaybackPositionUpdate(forceSync: true)
    }

    // Remove current episode from auto-play candidates (it's been fully played)
    if let currentId = currentEpisode?.id {
      removeFromAutoPlayCandidates(currentId)
    }

    // Check if sleep timer is set to "end of episode"
    if sleepTimerOption == .endOfEpisode {
      logger.info("Sleep timer: end of episode reached - stopping playback")
      sleepTimerOption = .off
      sleepTimerRemaining = 0
      currentTime = 0
      clearPlaybackState()
      return
    }

    // Check if there's a next episode in queue
    if !queue.isEmpty {
      logger.info("Playing next episode from queue")
      currentTime = 0
      playNextInQueue()
      return
    }

    // Check auto-play setting and try to play random unplayed episode
    let autoPlayEnabled = UserDefaults.standard.bool(forKey: Keys.autoPlayNextEpisode)
    // Top-scored first: candidates are kept in Up Next order.
    let nextCandidate = Self.nextAutoPlayEpisode(
      from: autoPlayCandidates, excluding: currentEpisode?.id,
      isCompleted: { PlaybackStateCoordinator.isCompleted(podcastTitle: $0.podcastTitle, episodeTitle: $0.title) }
    )
    if autoPlayEnabled, let nextEpisode = nextCandidate {
      let savedPosition = PlaybackStateCoordinator.savedPlaybackPosition(
        podcastTitle: nextEpisode.podcastTitle,
        episodeTitle: nextEpisode.title
      )
      logger.notice("Auto-playing next episode: \(nextEpisode.title, privacy: .public) at \(Int(savedPosition), privacy: .public)s")
      currentTime = 0
      play(
        episode: nextEpisode,
        audioURL: nextEpisode.audioURL,
        startTime: savedPosition,
        imageURL: nextEpisode.imageURL,
        useDefaultSpeed: savedPosition == 0
      )
      return
    }

    // No follow-up — leave the episode loaded but rewind the player to zero so
    // tapping Play actually replays from the start instead of sitting at the
    // end of the item (where AVPlayer.play() is a no-op). The suppress flag
    // keeps the periodic time observer from clobbering currentTime with the
    // pre-seek position before the seek completes.
    suppressTimeObserverUntilSeekLands = true
    currentTime = 0
    updateNowPlayingCurrentTime()
    updateNowPlayingPlaybackRate()
    player?.pause()
    player?.seek(
      to: .zero,
      toleranceBefore: .zero,
      toleranceAfter: .zero
    ) { [weak self] _ in
      Task { @MainActor in
        self?.suppressTimeObserverUntilSeekLands = false
      }
    }
    clearPlaybackState()
  }

  #if os(iOS)
  /// Held while nothing is audible but playback should resume: an episode
  /// ending and the next one starting, or a stream stalled on the network.
  /// Without audio, the background audio mode alone won't keep us running.
  private var playbackBackgroundTask: UIBackgroundTaskIdentifier = .invalid

  private func beginPlaybackBackgroundTask(_ name: String) {
    endPlaybackBackgroundTask()
    playbackBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
      MainActor.assumeIsolated { self?.endPlaybackBackgroundTask() }
    }
  }

  /// Ending the assertion when the caller returns is too early: a streamed
  /// episode is still buffering, nothing is audible yet, and iOS suspends us
  /// before it starts. Keep it until the player is actually playing, or
  /// nothing is going to play.
  private func releasePlaybackBackgroundTaskOncePlaying() {
    Task { [weak self] in
      // ponytail: 0.5s poll, at most 30s (the assertion's own budget) — runs once per episode end.
      for _ in 0..<60 {
        guard let self, self.isPlaying, self.player?.timeControlStatus != .playing else { break }
        try? await Task.sleep(for: .milliseconds(500))
      }
      self?.endPlaybackBackgroundTask()
    }
  }

  private func endPlaybackBackgroundTask() {
    guard playbackBackgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(playbackBackgroundTask)
    playbackBackgroundTask = .invalid
  }
  #endif

  // MARK: - Cleanup

  private func cleanup() {
    if let observer = timeObserver {
      player?.removeTimeObserver(observer)
      timeObserver = nil
    }
    cancelItemTasks()
    player?.pause()
    player = nil
  }

  /// Per-item observers and loads. The player itself survives for the next item.
  private func cancelItemTasks() {
    interruptionResumeTask?.cancel()
    interruptionResumeTask = nil
    playerEndedTask?.cancel()
    playerEndedTask = nil
    playerStalledTask?.cancel()
    playerStalledTask = nil
    playerFailedTask?.cancel()
    playerFailedTask = nil
    artworkFetchTask?.cancel()
    artworkFetchTask = nil
    durationLoadTask?.cancel()
    durationLoadTask = nil
  }

  // Note: This is a singleton designed to live for the app's lifetime.
  // No deinit needed - the singleton is never deallocated.
}

// MARK: - Supporting Models

// `PlaybackEpisode` lives in SharedCore/ — the watch target needs it too.

struct CaptionSegment: Identifiable, Sendable {
  let id = UUID()
  let startTime: TimeInterval
  let endTime: TimeInterval
  let text: String
}
