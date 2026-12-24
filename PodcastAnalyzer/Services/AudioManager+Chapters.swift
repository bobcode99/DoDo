import AVFoundation
import Foundation

extension AudioManager {
  var currentChapter: EpisodeChapter? { chapters.chapter(at: currentTime) }

  func loadChapters(for episode: PlaybackEpisode, from asset: AVURLAsset) {
    chapterLoadTask?.cancel()
    // The stored row: episodes that come from Up Next or CarPlay carry no show notes.
    let stored = PlaybackStateCoordinator.shared?.storedEpisode(for: episode)
    let showNotes = stored?.podcastEpisodeDescription ?? episode.episodeDescription
    let length = TimeInterval(stored?.duration ?? episode.duration ?? 0)
    chapterLoadTask = Task { [weak self] in
      let found = await EpisodeChapters.load(
        from: asset, chaptersURL: stored?.chaptersURL, showNotes: showNotes, duration: length)
      guard let self, !Task.isCancelled, self.currentEpisode?.id == episode.id else { return }
      self.chapters = found
    }
  }

  /// Jumps to `chapter` and plays from there.
  func play(chapter: EpisodeChapter) {
    // The rewind after a long pause would start before the chapter picked.
    pausedAt = nil
    seek(to: chapter.start)
    if !isPlaying { resume() }
  }
}
