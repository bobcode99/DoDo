import AVFoundation
import Foundation
import OSLog

extension AudioManager {
  static let sleepFadeDuration: TimeInterval = 10
  private static let sleepTimerRestartWindow: TimeInterval = 5 * 60

  func setSleepTimer(_ option: SleepTimerOption) {
    sleepTimerTask?.cancel()
    sleepTimerTask = nil
    sleepTimerOption = option
    endedSleepTimer = nil
    player?.volume = volume

    switch option {
    case .off:
      sleepTimerRemaining = 0
      logger.info("Sleep timer disabled")

    case .endOfEpisode:
      sleepTimerRemaining = 0
      logger.info("Sleep timer set to end of episode")

    case .endOfChapter:
      sleepTimerRemaining = 0
      logger.info("Sleep timer set to end of chapter")

    default:
      if let timerDuration = option.duration {
        sleepTimerRemaining = timerDuration
        startSleepTimerCountdown()
        logger.info("Sleep timer set for \(timerDuration / 60) minutes")
      }
    }
  }

  private func startSleepTimerCountdown() {
    sleepTimerTask?.cancel()
    sleepTimerTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard let self else { return }
        guard self.sleepTimerOption != .off else { break }
        self.updateSleepTimer()
      }
    }
  }

  private func updateSleepTimer() {
    guard sleepTimerOption != .off else { return }

    if sleepTimerOption.duration == nil {
      return
    }

    guard isPlaying else { return }

    if sleepTimerRemaining > 0 {
      sleepTimerRemaining -= 1
    }

    if sleepTimerRemaining < Self.sleepFadeDuration {
      player?.volume = volume * Float(max(sleepTimerRemaining, 0) / Self.sleepFadeDuration)
    }

    if sleepTimerRemaining <= 0 {
      triggerSleepTimer()
    }
  }

  /// Playing into the next chapter ends the timer; seeking into one doesn't.
  func endSleepTimerIfChapterEnded(from previous: TimeInterval, to time: TimeInterval) {
    guard sleepTimerOption == .endOfChapter, seeksInFlight == 0,
      chapters.contains(where: { previous < $0.start && $0.start <= time })
    else { return }
    // The clock skips small steps; left before the boundary, it would end the
    // restarted timer at this same chapter.
    currentTime = time
    triggerSleepTimer()
  }

  /// Playing again soon after the timer paused means still being awake, so the
  /// same timer starts over instead of leaving the rest of the night without
  /// one. Returns how much audio the fade made too quiet to follow.
  func takeUpEndedSleepTimer() -> TimeInterval {
    guard let ended = endedSleepTimer else { return 0 }
    endedSleepTimer = nil
    if Date().timeIntervalSince(ended.date) < Self.sleepTimerRestartWindow {
      logger.info("Playing again soon after the sleep timer ended - restarting it")
      setSleepTimer(ended.option)
    }
    return ended.option.duration == nil ? 0 : Self.sleepFadeDuration
  }

  /// Ends a timer set to stop with what's playing. The last chapter ends with
  /// the episode.
  func endSleepTimerWithItem() -> Bool {
    guard sleepTimerOption == .endOfEpisode || sleepTimerOption == .endOfChapter else { return false }
    logger.info("Sleep timer: end of episode reached - stopping playback")
    sleepTimerOption = .off
    sleepTimerRemaining = 0
    return true
  }

  func triggerSleepTimer() {
    logger.info("Sleep timer triggered - pausing playback")
    endedSleepTimer = (sleepTimerOption, Date())
    pause()
    player?.volume = volume
    sleepTimerTask?.cancel()
    sleepTimerTask = nil
    sleepTimerOption = .off
    sleepTimerRemaining = 0
  }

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

  var isSleepTimerActive: Bool {
    sleepTimerOption != .off
  }
}

enum SleepTimerOption: Equatable, CaseIterable {
  case off
  case endOfChapter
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
    case .endOfChapter: return "End of Chapter"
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
    case .endOfChapter: return nil
    case .endOfEpisode: return nil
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
    case .endOfChapter, .endOfEpisode: return "stop.circle"
    default: return "timer"
    }
  }
}
