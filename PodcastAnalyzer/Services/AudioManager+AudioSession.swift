import AVFoundation
import Foundation
import OSLog
#if os(iOS)
import UIKit
#endif

extension AudioManager {
  func setupAudioSession() {
    #if os(iOS)
    do {
      try Self.configureSessionCategory()
      logger.info("Audio session configured (will activate when playing)")
    } catch {
      logger.error("Audio session setup failed: \(error.localizedDescription, privacy: .public)")
    }
    #else
    logger.info("Audio manager initialized for macOS")
    #endif
  }

  #if os(iOS)
  private nonisolated static func configureSessionCategory() throws {
    try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
  }

  private static let sessionQueue = DispatchQueue(label: "com.podcast.analyzer.audiosession", qos: .userInitiated)
  #endif

  func activateAudioSession() {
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

  func deactivateAudioSession() {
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

  func setupInterruptionObserver() {
    #if os(iOS)
    interruptionTask = Task { @MainActor [weak self] in
      for await notification in NotificationCenter.default.notifications(named: AVAudioSession.didBecomeInactiveNotification) {
        self?.handleSessionDeactivated(notification)
      }
    }
    resumptionTask = Task { @MainActor [weak self] in
      for await notification in NotificationCenter.default.notifications(
        named: AVAudioSession.resumptionRecommendationNotification)
      {
        self?.handleResumptionRecommendation(notification)
      }
    }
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
        self.markNowPlayingPosition()
      }
    }
    logger.info("Audio interruption observer configured")
    #endif
  }

  private func handleSessionDeactivated(_ notification: Notification) {
    #if os(iOS)
    guard
      let context = notification.userInfo?[AVAudioSession.deactivationContextKey]
        as? AVAudioSession.DeactivationContext,
      context.source == .system
    else { return }
    if context.interruptionContext?.reason == .routeDisconnected { return }

    // A second deactivation while already paused (Siri over a call) must not
    // clear what the first one recorded.
    guard isPlaying else { return }
    wasPlayingBeforeInterruption = true
    player?.pause()
    pausedAt = Date()
    isPlaying = false
    markNowPlayingPosition()
    savePlaybackState()
    postPlaybackPositionUpdate(forceSync: true)
    logger.info("Session deactivated by the system: audio paused")
    #endif
  }

  private func handleResumptionRecommendation(_ notification: Notification) {
    #if os(iOS)
    let context = notification.userInfo?[AVAudioSession.resumptionContextKey]
      as? AVAudioSession.ResumptionContext
    guard context?.recommendation == .shouldResume, wasPlayingBeforeInterruption else {
      wasPlayingBeforeInterruption = false
      return
    }
    interruptionResumeTask?.cancel()
    interruptionResumeTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(0.8))
      guard let self, !Task.isCancelled else { return }
      self.resume()
      self.wasPlayingBeforeInterruption = false
      let tokenAtRetryStart = self.playbackStateGeneration
      try? await Task.sleep(for: .seconds(0.5))
      guard !Task.isCancelled, self.playbackStateGeneration == tokenAtRetryStart else {
        self.logger.info("Interruption retry aborted: user changed playback state during window")
        return
      }
      if !self.isPlaying, self.player?.rate == 0 {
        self.logger.warning("Interruption resume failed, retrying once")
        self.resume()
      } else {
        self.logger.info("Interruption ended: Audio resumed successfully")
      }
    }
    #endif
  }
}
