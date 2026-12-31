#if os(iOS)
import SwiftUI

/// On the episode page: finds the song at the end of the episode, then links to it.
struct EndingSongRow: View {
  let episodeID: String
  let audioURL: URL
  let localFile: URL?

  @Environment(\.openURL) private var openURL
  /// Nil until the episode was checked.
  @State private var songs: [EndingSong]?
  @State private var isSearching = false
  @State private var hasFailed = false

  var body: some View {
    VStack(spacing: 0) {
      if let songs, !songs.isEmpty {
        ForEach(songs) { song in
          Button { openURL(song.url) } label: {
            NavRowLabel(
              icon: "music.note", tint: .pink, title: "\(song.title)", subtitle: "\(song.artist)",
              artworkURL: song.artworkURL)
          }
          .accessibilityHint("Opens Apple Music")
        }
      } else {
        Button(action: search) {
          NavRowLabel(icon: "music.note", tint: .pink, title: "Find Ending Song", subtitle: subtitle)
        }
        .disabled(isSearching)
      }
    }
    .buttonStyle(.plain)
    .onAppear { songs = EndingSongFinder.saved(for: episodeID) }
  }

  private var subtitle: LocalizedStringKey {
    if isSearching { return "Checking the end of the episode…" }
    if hasFailed { return "Couldn't check. Try again, or download the episode first." }
    return songs == nil ? "Checks the last few minutes with Shazam" : "No song found"
  }

  private func search() {
    isSearching = true
    hasFailed = false
    Task {
      do {
        songs = try await EndingSongFinder.find(episodeID: episodeID, audioURL: audioURL, localFile: localFile)
      } catch {
        hasFailed = true
      }
      isSearching = false
    }
  }
}
#endif
