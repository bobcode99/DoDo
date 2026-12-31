//
//  WatchSessionManager.swift
//  DoDoWatch
//
//  The watch end of the phone link. Only two jobs: hold the latest now-playing
//  snapshot the phone pushed, and send transport commands back.
//
//  Everything durable — subscriptions, progress, Up Next — travels through
//  CloudKit instead, which is why this file is a fraction of the size of
//  Pocket Casts' SessionManager + WatchDataManager pair.
//

import Foundation
import Observation
import OSLog
import WatchConnectivity
import WidgetKit

private nonisolated let logger = Logger(subsystem: "com.jn.PodcastAnalyzer.watch", category: "Connectivity")

@MainActor
@Observable
final class WatchSessionManager: NSObject {
  static let shared = WatchSessionManager()

  /// Last state the phone pushed. Nil until the first context arrives.
  private(set) var nowPlaying: WidgetPlaybackData?
  /// The phone's Up Next, in its order. Empty until the phone sends one.
  private(set) var upNext: [PlaybackEpisode] = []
  private(set) var library = WatchLibrarySnapshot()
  private(set) var hasLibrary = false
  private(set) var isReachable = false

  private override init() {
    super.init()
  }

  func activate() {
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    session.delegate = self
    session.activate()
    // Nothing else belongs here. `activate()` is asynchronous, and every other
    // member of WCSession — receivedApplicationContext, isReachable,
    // sendMessage, transferUserInfo — no-ops and logs
    // "WCSession has not been activated" until the delegate callback lands.
    // Reading the waiting context and asking for state both moved into
    // `session(_:activationDidCompleteWith:error:)`.
  }

  // MARK: - Sending

  func send(_ command: WatchCommand) {
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    guard session.activationState == .activated else {
      logger.error("Not activated; dropping command")
      return
    }
    guard let data = try? JSONEncoder().encode(command) else { return }
    let message = [WatchMessageKey.command: data]

    // A library edit must land even if late, and a failed sendMessage is gone
    // for good while the watch already shows the edit.
    if session.isReachable, !command.editsLibrary {
      session.sendMessage(message, replyHandler: nil, errorHandler: Self.logSendFailure)
    } else if session.isCompanionAppInstalled {
      // Queued for the next time the phone is awake. Transport commands are
      // near-useless late, but delivering a stale pause beats silently
      // dropping the tap.
      session.transferUserInfo(message)
    } else {
      // No counterpart to queue against. Without this guard the transfer is
      // accepted and then discarded by the daemon with
      // "dropping as pairingIDs no longer match", which is what an unpaired
      // watch simulator produces on every send.
      logger.info("No companion app installed; dropping command")
    }
  }

  /// Plays `episode` on the phone; `onDelivered` runs only once the phone has
  /// the command, so a failed send leaves the watch playing.
  func handOff(_ episode: PlaybackEpisode, at time: TimeInterval, onDelivered: @escaping @MainActor () -> Void) {
    let session = WCSession.default
    guard WCSession.isSupported(), session.activationState == .activated, session.isReachable,
      let data = try? JSONEncoder().encode(WatchCommand.play(episode, at: time))
    else { return }
    session.sendMessage(
      [WatchMessageKey.command: data], replyHandler: Self.onReply(onDelivered),
      errorHandler: Self.logSendFailure)
  }

  /// Built here so the closure isn't main-actor isolated: WCSession calls it on its own queue.
  private nonisolated static func onReply(
    _ action: @escaping @MainActor () -> Void
  ) -> @Sendable ([String: Any]) -> Void {
    { _ in Task { @MainActor in action() } }
  }

  /// Nil when the phone is out of reach.
  func transcript(podcastTitle: String, episodeTitle: String, at time: TimeInterval?) async -> WatchTranscript? {
    let session = WCSession.default
    guard WCSession.isSupported(), session.activationState == .activated, session.isReachable,
      let data = try? JSONEncoder().encode(
        WatchCommand.transcript(podcastTitle: podcastTitle, episodeTitle: episodeTitle, at: time))
    else { return nil }
    return await Self.ask([WatchMessageKey.command: data])
  }

  /// Built here for the same reason as `onReply`.
  private nonisolated static func ask(_ message: [String: Data]) async -> WatchTranscript? {
    await withCheckedContinuation { continuation in
      WCSession.default.sendMessage(message) { reply in
        let data = reply[WatchMessageKey.transcript] as? Data
        continuation.resume(returning: data.flatMap { try? JSONDecoder().decode(WatchTranscript.self, from: $0) })
      } errorHandler: { error in
        logSendFailure(error)
        continuation.resume(returning: nil)
      }
    }
  }

  func setSaved(_ episode: WatchPlayableEpisode, _ saved: Bool) {
    library.saved.removeAll { WatchPlayableEpisode(playbackEpisode: $0).progressKey == episode.progressKey }
    if saved { library.saved.insert(episode.playbackEpisode, at: 0) }
    send(.setSaved(episode.playbackEpisode, saved))
  }

  func setEpisodeCount(_ count: Int, rssUrl: String) {
    library.showEpisodeCounts[rssUrl] = count == 0 ? nil : count
    send(.setWatchEpisodeCount(rssUrl: rssUrl, count: count))
  }

  func isSaved(_ episode: WatchPlayableEpisode) -> Bool {
    library.saved.contains { WatchPlayableEpisode(playbackEpisode: $0).progressKey == episode.progressKey }
  }

  /// Reads the clock, so a phone that stopped reporting stops counting.
  var phoneIsPlaying: Bool { nowPlaying?.isLive() == true }

  var watchIsSource: Bool {
    let player = WatchAudioPlayer.shared
    return player.episode != nil && (player.isPlaying || !phoneIsPlaying)
  }

  func report(_ status: WatchStatus) {
    guard WCSession.isSupported(), WCSession.default.activationState == .activated,
      let data = try? JSONEncoder().encode(status)
    else { return }
    do {
      try WCSession.default.updateApplicationContext([WatchMessageKey.watchStatus: data])
    } catch {
      logger.error("Status push failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// WCSession calls this on its own queue. A closure written inline in this
  /// main-actor class is main-actor isolated and traps there, which crashed
  /// the app whenever a send timed out.
  private nonisolated static func logSendFailure(_ error: any Error) {
    logger.error("Command send failed: \(error.localizedDescription, privacy: .public)")
  }

  // MARK: - Receiving

  private func apply(_ context: PhoneContext) {
    if let upNext = context.upNext { self.upNext = upNext }
    if let library = context.library, library != self.library || !hasLibrary {
      self.library = library
      hasLibrary = true
      Task { await WatchDownloadManager.shared.reconcile() }
    }
    guard let snapshot = context.nowPlaying,
      Self.isNewer(snapshot, than: nowPlaying)
    else { return }
    nowPlaying = snapshot
    // The watch face follows the phone unless the watch is playing its own
    // episode, which publishes its own state (WatchAudioPlayer).
    guard !WatchAudioPlayer.shared.isPlaying else { return }
    let isLive = snapshot.isLive()
    // The payload carries no playback rate, so the span assumes 1x.
    let next = WatchComplicationState(
      episodeTitle: snapshot.episodeTitle,
      podcastTitle: snapshot.podcastTitle,
      progress: snapshot.progress,
      isPlaying: isLive,
      playingSpan: isLive
        ? WatchComplicationState.span(
          position: snapshot.currentTime, duration: snapshot.duration, at: snapshot.lastUpdated)
        : nil
    )
    guard next.needsReload(replacing: WatchComplicationStore.read()) else { return }
    WatchComplicationStore.write(next)
    WidgetCenter.shared.reloadTimelines(ofKind: WatchComplicationStore.widgetKind)
  }
}

extension WatchSessionManager {
  /// Contexts queue while the watch sleeps and can land late; applying an
  /// older one would jump the clock backwards, so the newer stamp wins.
  nonisolated static func isNewer(_ snapshot: WidgetPlaybackData, than current: WidgetPlaybackData?) -> Bool {
    guard let current else { return true }
    return snapshot.lastUpdated >= current.lastUpdated
  }
}

/// What one phone context carries, decoded. Either part can be missing.
nonisolated struct PhoneContext: Sendable {
  var nowPlaying: WidgetPlaybackData?
  var upNext: [PlaybackEpisode]?
  var library: WatchLibrarySnapshot?

  /// Decoded off the main actor so only the `Sendable` result crosses the hop —
  /// a `[String: Any]` cannot cross one at all.
  init(_ context: [String: Any]) {
    let decoder = JSONDecoder()
    if let data = context[WatchMessageKey.nowPlaying] as? Data {
      nowPlaying = try? decoder.decode(WidgetPlaybackData.self, from: data)
    }
    if let data = context[WatchMessageKey.upNext] as? Data {
      upNext = try? decoder.decode([PlaybackEpisode].self, from: data)
    }
    if let data = context[WatchMessageKey.library] as? Data {
      library = try? decoder.decode(WatchLibrarySnapshot.self, from: data)
    }
  }
}

extension WatchSessionManager: WCSessionDelegate {
  nonisolated func session(
    _ session: WCSession,
    activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?
  ) {
    if let error {
      logger.error("Activation failed: \(error.localizedDescription, privacy: .public)")
      return
    }
    guard activationState == .activated else { return }

    // Only now is the session usable. A context delivered while the app was
    // not running is waiting in `receivedApplicationContext`; decoded here,
    // off the main actor, because the raw [String: Any] cannot cross the hop.
    let context = PhoneContext(session.receivedApplicationContext)
    let reachable = session.isReachable

    Task { @MainActor in
      self.isReachable = reachable
      self.apply(context)
      if context.nowPlaying == nil {
        // Never received one. The phone only pushes from its playback funnel,
        // so if nothing has played since this watch app was installed there is
        // nothing waiting — ask, which also wakes the phone app.
        self.send(.requestNowPlaying)
      }
    }
  }

  nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
    let decoded = PhoneContext(context)
    Task { @MainActor in self.apply(decoded) }
  }

  nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
    let reachable = session.isReachable
    Task { @MainActor in
      self.isReachable = reachable
      // Cold start out of range: the request sent at activation went nowhere,
      // and the phone has no reason to push on its own. Ask once the link is
      // actually up rather than showing "nothing playing" until playback
      // happens to change on the phone.
      if reachable, self.nowPlaying == nil { self.send(.requestNowPlaying) }
    }
  }
}

extension WatchCommand {
  fileprivate var editsLibrary: Bool {
    switch self {
    case .setSaved, .setWatchEpisodeCount, .unsubscribe: true
    case .togglePlayPause, .skipForward, .skipBackward, .seek, .setRate, .play, .requestNowPlaying,
      .transcript: false
    }
  }
}
