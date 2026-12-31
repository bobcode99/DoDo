import Foundation
import OSLog

/// Skips the music in shows that have "Skip Music" on. Needs the downloaded
/// file: the whole of it is checked, and a stream's times aren't exact.
extension AudioManager {
  /// Shorter music is a jingle between two topics, over before anyone minds.
  private nonisolated static let shortestSkip: TimeInterval = 20
  /// Quiet or spoken parts this short are still the same music.
  private nonisolated static let longestBreak: TimeInterval = 10

  func findMusicToSkip(in url: URL) {
    musicToSkip = []
    guard currentOverrides.skipsMusic, url.isFileURL else { return }
    musicSearchTask = Task { [weak self] in
      let music = await Self.music(in: url)
      guard !Task.isCancelled, let self else { return }
      musicToSkip = Self.worthSkipping(music)
      keepMusic(at: currentTime)
      logger.info("\(self.musicToSkip.count) stretches of music to skip")
    }
  }

  // ponytail: checks the file again on every load. Keep the answer if it turns
  // out to cost much battery on a phone.
  @concurrent
  private nonisolated static func music(in url: URL) async -> [MusicDetectionService.TimeRange] {
    await MusicDetectionService.detectMusicRanges(in: url, overlap: 0)
  }

  nonisolated static func worthSkipping(
    _ music: [MusicDetectionService.TimeRange]
  ) -> [MusicDetectionService.TimeRange] {
    var joined: [MusicDetectionService.TimeRange] = []
    for range in music {
      if let last = joined.last, range.start - last.end <= longestBreak {
        joined[joined.count - 1] = .init(start: last.start, end: range.end)
      } else {
        joined.append(range)
      }
    }
    return joined.filter { $0.duration >= shortestSkip }
  }

  /// True when playback just ran into music and was moved past it.
  func skipMusic(from previous: TimeInterval, to time: TimeInterval) -> Bool {
    guard let music = musicToSkip.first(where: { previous < $0.start && $0.start <= time }) else { return false }
    logger.info("Skipping music from \(Int(music.start))s to \(Int(music.end))s")
    if duration > 0, music.end >= duration - 5 {
      handlePlaybackEnded()
    } else {
      seek(to: music.end)
    }
    return true
  }

  /// Someone who jumps to music, or just before it, wants to hear it.
  func keepMusic(at time: TimeInterval) {
    musicToSkip.removeAll { $0.start - 10 <= time && time < $0.end }
  }
}
