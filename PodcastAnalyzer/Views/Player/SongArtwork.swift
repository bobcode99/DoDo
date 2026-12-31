import MusicKit
import SwiftUI

/// A song's cover, filling the frame it is given. Songs from the music picker
/// can carry a cover address only MusicKit's own view knows how to load.
struct SongArtwork: View {
  let song: QueuedSong

  var body: some View {
    Color.gray.opacity(0.3)
      .overlay {
        if let artwork = song.song.artwork {
          GeometryReader { proxy in
            ArtworkImage(artwork, width: proxy.size.width, height: proxy.size.height)
          }
        } else {
          Image(systemName: "music.note").foregroundStyle(.secondary)
        }
      }
  }
}
