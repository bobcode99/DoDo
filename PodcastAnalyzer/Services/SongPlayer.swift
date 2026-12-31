import Foundation
@preconcurrency import MusicKit

/// Plays one Apple Music song at a time. The simulator can't play Apple Music,
/// so tests put their own player here.
@MainActor
protocol SongPlayer: AnyObject {
  var status: MusicPlayer.PlaybackStatus { get }
  var time: TimeInterval { get set }
  func play(_ song: Song) async throws
  func resume() async throws
  func pause()
  func stop()
}

@MainActor
final class AppleMusicSongPlayer: SongPlayer {
  private var player: ApplicationMusicPlayer { .shared }

  var status: MusicPlayer.PlaybackStatus { player.state.playbackStatus }

  var time: TimeInterval {
    get { player.playbackTime }
    set { player.playbackTime = newValue }
  }

  func play(_ song: Song) async throws {
    player.queue = [song]
    player.state.repeatMode = MusicPlayer.RepeatMode.none
    player.state.shuffleMode = .off
    try await player.play()
  }

  func resume() async throws { try await player.play() }
  func pause() { player.pause() }
  func stop() { player.stop() }
}
