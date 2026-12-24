//
//  WatchAudioPlayer.swift
//  DoDoWatch
//

import AVFoundation
import Foundation
import NowPlaying
import Observation
import OSLog
import SwiftData
import WidgetKit

private let logger = Logger(subsystem: "com.jn.PodcastAnalyzer.watch", category: "Playback")

@MainActor
@Observable
final class WatchAudioPlayer {
  static let shared = WatchAudioPlayer()

  private(set) var episode: WatchPlayableEpisode?
  private(set) var isPlaying = false
  private(set) var currentTime: TimeInterval = 0
  private(set) var duration: TimeInterval = 0

  /// Set when the item itself failed — a dead enclosure URL, a 404, an
  /// unplayable codec. Without it a failed stream looks identical to one that
  /// is merely buffering: the clock sits at 0:00 and the pause button stays
  /// lit forever, because `play()` reports success the moment AVPlayer accepts
  /// the URL rather than when it manages to decode anything.
  private(set) var failureMessage: String?

  var skipBackInterval: TimeInterval = 15
  var skipForwardInterval: TimeInterval = 30

  /// Offered in the system Now Playing "…" menu.
  static let supportedRates: [Float] = [0.8, 1, 1.25, 1.5, 1.75, 2]
  private static let rateKey = "watchPlaybackRate"
  private(set) var rate: Float = {
    let stored = UserDefaults.standard.float(forKey: "watchPlaybackRate")
    return stored > 0 ? stored : 1
  }()

  private var player: AVPlayer?
  /// Bumped by every teardown. A `play(_:)` that resumes from the session
  /// activation await after a newer play or a `stop()` must not build its player.
  private var playRequest = 0
  private var timeObserver: Any?
  /// Set when the caller wants playback to resume from a saved position; the
  /// seek only lands once the item reports a usable duration.
  private var pendingResume: TimeInterval?
  private var wantsPlayback = false
  private var statusObservation: NSKeyValueObservation?
  private var timeControlObservation: NSKeyValueObservation?
  private var endObserverTask: Task<Void, Never>?
  @ObservationIgnored private var mediaSession: MediaSession<WatchAudioPlayer>?
  @ObservationIgnored private var context: ModelContext?
  private var nowPlayingElapsed: TimeInterval = 0
  private var nowPlayingTimestamp = Date.now
  /// Position last written to the progress store, so playback checkpoints every
  /// `checkpointInterval` instead of only on pause — a watch app is suspended
  /// or killed mid-episode far more often than a phone app.
  private var lastPersistedTime: TimeInterval = 0
  static let checkpointInterval: TimeInterval = 30

  private static let lastEpisodeKey = "watchLastEpisode"
  private static let lastPositionKey = "watchLastPosition"

  private init() {
    observeAudioSession()
    restoreLastEpisode()
  }

  func setModelContainer(_ container: ModelContainer) {
    context = container.mainContext
  }

  var progress: Double {
    guard duration > 0 else { return 0 }
    return min(currentTime / duration, 1)
  }

  // MARK: - Transport

  func play(_ episode: WatchPlayableEpisode, resumingAt position: TimeInterval = 0) async {
    // progressKey, not id: a show's feed rows use the audio URL as their id.
    if self.episode?.progressKey == episode.progressKey, player != nil {
      resume()
      return
    }

    teardown()
    let request = playRequest

    // Up Next and Shows hand over the remote URL; a copy already on the watch
    // must still win, or a downloaded episode streams (or fails off-network).
    var episode = episode
    if episode.localPath == nil,
      let download = WatchDownloadManager.shared.downloadedModel(for: episode.progressKey)
    {
      episode.localPath = download.localPath
    }

    guard let url = episode.playbackURL else {
      logger.error("No playable URL for \(episode.title, privacy: .public)")
      self.episode = episode
      failureMessage = String(localized: "This episode has no playable audio.")
      return
    }

    self.episode = episode
    failureMessage = nil
    currentTime = position
    lastPersistedTime = position
    duration = 0
    pendingResume = position > 0 ? position : nil
    saveLastEpisode()

    let activated = await activateSession()
    // A newer play() or a stop() tore down while this call waited; the
    // player it would build now has nothing to stop it, so build none.
    guard request == playRequest else { return }
    guard activated else { return }
    claimNowPlaying()

    let item = AVPlayerItem(url: url)
    // KVO rather than a check inside the periodic observer: a failed item never
    // advances its clock, so that observer would never fire to notice.
    statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      guard item.status == .failed else { return }
      let message = item.error?.localizedDescription
      Task { @MainActor in self?.handleItemFailure(message) }
    }

    endObserverTask = Task { [weak self] in
      for await _ in NotificationCenter.default.notifications(
        named: AVPlayerItem.didPlayToEndTimeNotification, object: item)
      {
        self?.handleItemEnded()
      }
    }

    let player = AVPlayer(playerItem: item)
    // play() starts at defaultRate, so the chosen speed survives pause/resume.
    player.defaultRate = rate
    self.player = player
    observeTime(on: player)
    // The system pauses the player itself — a call, Siri, headphones taken
    // off, the item ending. Mirror that, or the UI keeps showing Pause over
    // silence.
    timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
      guard player.timeControlStatus == .paused else { return }
      Task { @MainActor in self?.systemDidPause() }
    }
    player.play()
    isPlaying = true
    wantsPlayback = true
    publishPlaybackState()
  }

  func togglePlayPause() {
    isPlaying ? pause() : resume()
  }

  func pause() {
    player?.pause()
    isPlaying = false
    wantsPlayback = false
    publishPlaybackState()
    persistProgress()
  }

  func resume() {
    guard let player else {
      // Restored after a relaunch, or torn down after a failure: build the
      // player again from where it stopped.
      if let episode {
        Task { await play(episode, resumingAt: currentTime) }
      }
      return
    }
    wantsPlayback = true
    Task {
      let activated = await activateSession()
      guard wantsPlayback, self.player === player else { return }
      guard activated else {
        wantsPlayback = false
        return
      }
      player.play()
      isPlaying = true
      publishPlaybackState()
      claimNowPlaying()
    }
  }

  /// Before every start, not just the first: the system deactivates a
  /// suspended app's session, and activating is when watchOS checks for a
  /// usable output and, if there is none (no headphones, speaker off on the
  /// charger), shows its own "Choose where to play audio" sheet. Fails when the
  /// listener cancels that sheet or nothing can play.
  private func activateSession() async -> Bool {
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
      try await session.activate()
      return true
    } catch {
      logger.error("Audio session activation failed: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  func seek(to time: TimeInterval) {
    guard let player else { return }
    let clamped = max(0, duration > 0 ? min(time, duration) : time)
    player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600))
    currentTime = clamped
    publishPlaybackState()
    persistProgress()
  }

  func setRate(_ newRate: Float) {
    rate = newRate
    UserDefaults.standard.set(newRate, forKey: Self.rateKey)
    player?.defaultRate = newRate
    if isPlaying { player?.rate = newRate }
    publishPlaybackState()
  }

  func skipForward() { seek(to: currentTime + skipForwardInterval) }
  func skipBackward() { seek(to: currentTime - skipBackInterval) }

  /// Call when leaving the player so a half-listened episode is not lost.
  func checkpoint() { persistProgress() }

  /// Playback moved to the iPhone. Clearing the episode empties this watch's
  /// Now Playing, so the system player switches to showing the phone's.
  func stop() {
    teardown()
    episode = nil
    UserDefaults.standard.removeObject(forKey: Self.lastEpisodeKey)
    mediaSession = nil
    publishPlaybackState()
    Task {
      // An episode started since stop() owns the session now.
      guard episode == nil else { return }
      _ = try? await AVAudioSession.sharedInstance().deactivate(options: .notifyOthersOnDeactivation)
    }
  }

  // MARK: - Time

  private func observeTime(on player: AVPlayer) {
    // 1s rather than the phone's 0.25s: the watch only draws a coarse scrubber
    // and a clock, and each tick is a main-actor hop plus a redraw.
    let interval = CMTime(seconds: 1, preferredTimescale: 600)
    timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) {
      [weak self] time in
      MainActor.assumeIsolated {
        guard let self else { return }
        // NaN until the item is ready, and a NaN here propagates into
        // `progress` and then into a ProgressView, which draws nothing and
        // logs for every tick afterwards.
        if time.seconds.isFinite { self.currentTime = time.seconds }
        // Forward progress only: until the resume seek lands the item reports
        // ~0, which must not overwrite the saved position. A seek back
        // persists itself.
        if self.currentTime - self.lastPersistedTime >= Self.checkpointInterval {
          self.persistProgress()
        }

        if let itemDuration = player.currentItem?.duration.seconds,
          itemDuration.isFinite, itemDuration > 0
        {
          self.duration = itemDuration
          if let resume = self.pendingResume {
            self.pendingResume = nil
            self.seek(to: resume)
          }
        }
      }
    }
  }

  /// Stops the transport and tells the user, instead of leaving the UI in a
  /// permanent "playing" state that never moves.
  private func handleItemFailure(_ message: String?) {
    logger.error("Playback item failed: \(message ?? "unknown", privacy: .public)")
    // Drop the dead player so tapping the episode again builds a new one;
    // resume() on a failed item does nothing.
    teardown()
    failureMessage = message ?? String(localized: "Couldn't play this episode.")
    publishPlaybackState()
  }

  /// The episode played to the end: record it as finished and park at 0:00 so
  /// Play starts it again instead of sitting on the last frame.
  private func handleItemEnded() {
    let finished = episode?.progressKey
    if duration > 0 { currentTime = duration }
    persistProgress()
    currentTime = 0
    lastPersistedTime = 0
    UserDefaults.standard.set(0, forKey: Self.lastPositionKey)
    teardown()
    publishPlaybackState()
    Task { await WatchDownloadManager.shared.reconcile() }
    if let finished { Task { await playNext(after: finished) } }
  }

  // MARK: - Up Next

  private func playNext(after finished: String) async {
    let queue = (try? context?.fetch(FetchDescriptor<QueueItemModel>(sortBy: [SortDescriptor(\.position)]))) ?? []
    let upNext = HomeView.merged(
      queue: queue.map(WatchPlayableEpisode.init(queueItem:)), phoneUpNext: WatchSessionManager.shared.upNext)
    let next = await Self.nextEpisode(
      from: upNext, excluding: finished, isCompleted: WatchProgressStore.shared.isCompleted,
      isDownloaded: WatchDownloadManager.shared.isDownloaded
    ) { await Self.isReachable($0.audioURL) }
    // The user started something else while the probe ran.
    guard let next, episode?.progressKey == finished, player == nil else { return }
    logger.info("Up Next: playing \(next.title, privacy: .public)")
    await play(next, resumingAt: WatchProgressStore.shared.resumePosition(for: next))
  }

  /// The first unfinished episode in Up Next order, or, when it can't stream,
  /// the first one already on the watch. At most one network check: nothing
  /// is playing while this runs, and watchOS can suspend the app at any point.
  static func nextEpisode(
    from upNext: [WatchPlayableEpisode],
    excluding finished: String,
    isCompleted: (String) -> Bool,
    isDownloaded: (String) -> Bool,
    isReachable: (WatchPlayableEpisode) async -> Bool
  ) async -> WatchPlayableEpisode? {
    let candidates = upNext.filter { $0.progressKey != finished && !isCompleted($0.progressKey) }
    guard let first = candidates.first else { return nil }
    if isDownloaded(first.progressKey) { return first }
    if await isReachable(first) { return first }
    return candidates.dropFirst().first { isDownloaded($0.progressKey) }
  }

  /// A HEAD request rather than NWPathMonitor: watchOS keeps a path monitor
  /// unsatisfied for apps that aren't streaming at that moment (TN3135).
  private static func isReachable(_ urlString: String) async -> Bool {
    guard let url = URL(string: urlString) else { return false }
    var request = URLRequest(url: url, timeoutInterval: 5)
    request.httpMethod = "HEAD"
    return (try? await URLSession.shared.data(for: request)) != nil
  }

  var holdsCurrentFile: Bool { player != nil }

  /// Something other than our own pause() stopped playback.
  private func systemDidPause() {
    guard isPlaying, player?.timeControlStatus == .paused else { return }
    isPlaying = false
    persistProgress()
    publishPlaybackState()
  }

  private func teardown() {
    playRequest += 1
    wantsPlayback = false
    persistProgress()
    endObserverTask?.cancel()
    endObserverTask = nil
    timeControlObservation?.invalidate()
    timeControlObservation = nil
    statusObservation?.invalidate()
    statusObservation = nil
    if let timeObserver { player?.removeTimeObserver(timeObserver) }
    timeObserver = nil
    player?.pause()
    player = nil
    isPlaying = false
  }

  // MARK: - Progress

  /// Writes into the CloudKit-mirrored row, stamping `updatedAt` and
  /// `deviceName` so the phone's PlaybackProgressSyncCoordinator can resolve
  /// last-writer-wins without any watch-specific merge logic.
  private func persistProgress() {
    guard let episode, currentTime > 0 else { return }
    lastPersistedTime = currentTime
    UserDefaults.standard.set(currentTime, forKey: Self.lastPositionKey)
    WatchProgressStore.shared.record(
      id: episode.progressKey,
      position: currentTime,
      duration: duration
    )
  }

  // MARK: - Last episode

  /// Remembered across launches so Now Playing opens on what was playing, with
  /// Play ready, rather than "Pick an episode".
  private func saveLastEpisode() {
    guard let episode, let data = try? JSONEncoder().encode(episode) else { return }
    UserDefaults.standard.set(data, forKey: Self.lastEpisodeKey)
  }

  private func restoreLastEpisode() {
    guard let data = UserDefaults.standard.data(forKey: Self.lastEpisodeKey),
      let saved = try? JSONDecoder().decode(WatchPlayableEpisode.self, from: data)
    else { return }
    episode = saved
    currentTime = UserDefaults.standard.double(forKey: Self.lastPositionKey)
    lastPersistedTime = currentTime
    // So a Play from AirPods reaches the watch after a relaunch. Deferred: this
    // runs inside `shared`'s initializer.
    Task { self.claimNowPlaying() }
  }

  private func observeAudioSession() {
    let center = NotificationCenter.default
    let session = AVAudioSession.sharedInstance()
    _ = center.addObserver(
      forName: AVAudioSession.resumptionRecommendationNotification, object: session, queue: .main
    ) { [weak self] notification in
      let context = notification.userInfo?[AVAudioSession.resumptionContextKey]
        as? AVAudioSession.ResumptionContext
      guard context?.recommendation == .shouldResume else { return }
      MainActor.assumeIsolated { self?.resumeAfterInterruption() }
    }
    _ = center.addObserver(
      forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
    ) { [weak self] notification in
      let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
        .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
      guard reason == .oldDeviceUnavailable else { return }
      MainActor.assumeIsolated { self?.wantsPlayback = false }
    }
  }

  private func resumeAfterInterruption() {
    guard wantsPlayback, player != nil else { return }
    resume()
  }

  private func publishPlaybackState() {
    nowPlayingElapsed = currentTime
    nowPlayingTimestamp = .now
    publishComplicationState()
  }

  private func claimNowPlaying() {
    guard mediaSession == nil else { return }
    let session = MediaSession(self)
    mediaSession = session
    Task {
      do {
        try await session.requestToBecomeApplicationPrimary()
      } catch {
        if mediaSession === session { mediaSession = nil }
        logger.error("Now Playing claim failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Pushed to the watch face. Not on every tick — complication reloads are a
  /// scarce budget on watchOS, and the face advances a playing ring by itself.
  private func publishComplicationState() {
    let next =
      episode.map {
        WatchComplicationState(
          episodeTitle: $0.title,
          podcastTitle: $0.podcastTitle,
          progress: progress,
          isPlaying: isPlaying,
          playingSpan: isPlaying
            ? WatchComplicationState.span(
              position: currentTime, duration: duration, rate: Double(rate), at: .now)
            : nil
        )
      } ?? .empty

    guard next.needsReload(replacing: WatchComplicationStore.read()) else { return }

    WatchComplicationStore.write(next)
    WidgetCenter.shared.reloadTimelines(ofKind: WatchComplicationStore.widgetKind)
  }
}

extension WatchAudioPlayer: @MainActor MediaSessionRepresentable {
  var id: String { "DoDoWatch" }

  var content: (any MediaContentRepresentable)? {
    guard let episode else { return nil }
    return PodcastContent(
      id: episode.progressKey,
      episodeTitle: episode.title,
      showName: episode.podcastTitle,
      releaseDate: episode.pubDate,
      type: .audio,
      duration: duration > 0 ? .finite(duration) : nil,
      artwork: Artwork.podcastCover(episode.imageURL)
    )
  }

  var playbackSnapshot: MediaPlaybackSnapshot? {
    guard episode != nil else { return nil }
    return MediaPlaybackSnapshot(
      state: isPlaying ? .playing(rate: rate) : .paused,
      defaultPlaybackRate: rate,
      elapsedTime: nowPlayingElapsed,
      timestamp: nowPlayingTimestamp
    )
  }

  var commands: [MediaCommand] {
    [
      .play { self.resume() },
      .pause { self.pause() },
      .togglePlayPause { self.togglePlayPause() },
      .changePlaybackRate(supported: Self.supportedRates) { self.setRate($0) },
      .seekToPosition { self.seek(to: $0) },
      .skipForward(preferredIntervals: [skipForwardInterval]) { _ in self.skipForward() },
      .skipBackward(preferredIntervals: [skipBackInterval]) { _ in self.skipBackward() },
      // AirPods double and triple presses arrive only as next and previous,
      // as on iPhone.
      .next { self.skipForward() },
      .previous { self.skipBackward() },
    ]
  }
}
