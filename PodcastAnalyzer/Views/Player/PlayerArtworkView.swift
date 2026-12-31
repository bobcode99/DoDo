import SwiftUI

struct PlayerArtworkView: View {
    let imageURL: URL?
    /// Set while a song plays: its cover then replaces `imageURL`.
    var song: QueuedSong?
    let isPlaying: Bool

    /// Largest side; the cover shrinks to fit whatever space it is given.
    let maxSize: CGFloat
    private let playingScale: CGFloat = 1.08

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scale: CGFloat { isPlaying && !reduceMotion ? playingScale : 1 }

    var body: some View {
        Color.gray.opacity(0.3)
            .overlay {
                if let song {
                    SongArtwork(song: song)
                } else {
                    CachedAsyncImage(url: imageURL) { image in
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } placeholder: {
                        Image(systemName: "music.note")
                            .font(.system(size: 60))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 16))
            .shadow(
                color: .black.opacity(isPlaying ? 0.4 : 0.25),
                radius: isPlaying ? 25 : 15,
                x: 0,
                y: isPlaying ? 12 : 8
            )
            .scaleEffect(scale)
            .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.7, blendDuration: 0), value: isPlaying)
            // Last, so the rounding and shadow follow the cover, not this wider frame.
            .frame(maxWidth: maxSize, maxHeight: maxSize)
            .accessibilityElement()
            .accessibilityLabel("Episode artwork")
            .accessibilityAddTraits(.isImage)
    }
}
