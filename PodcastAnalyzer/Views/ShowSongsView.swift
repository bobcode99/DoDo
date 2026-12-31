#if os(iOS)
import SwiftUI

/// Every song found in a show's episodes, and the button that makes them an
/// Apple Music playlist.
struct ShowSongsView: View {
  let show: String

  @Environment(\.dismiss) private var dismiss
  @State private var saving = Saving.ready
  @State private var problem: SongPlaylist.Problem?
  @State private var hasFailed = false

  private enum Saving { case ready, working, done }

  private var episodes: [SongFinder.EpisodeSongs] { SongFinder.shared.songs(inShow: show) }

  var body: some View {
    let episodes = episodes
    NavigationStack {
      List {
        if !episodes.isEmpty {
          Section {
            saveButton(episodes.flatMap(\.songs))
          } footer: {
            Text("Makes a playlist named after the show. Save again to add songs found later.")
          }
        }
        ForEach(episodes, id: \.title) { episode in
          Section(episode.title) {
            ForEach(episode.songs) { song in
              Link(destination: song.url) {
                HStack(spacing: 12) {
                  CachedArtworkImage(urlString: song.artworkURL?.absoluteString ?? "", size: 44, cornerRadius: 6)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).foregroundStyle(.primary)
                    Text(song.artist).font(.subheadline).foregroundStyle(.secondary)
                  }
                }
              }
              .buttonStyle(.plain)
              .accessibilityHint("Opens Apple Music")
            }
          }
        }
      }
      .overlay {
        if episodes.isEmpty {
          ContentUnavailableView(
            "No Songs Yet", systemImage: "music.note",
            description: Text("Open an episode of this show and tap Find Songs."))
        }
      }
      .navigationTitle("Songs")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close", systemImage: "xmark") { dismiss() }
        }
      }
      .alert("Couldn't Save the Playlist", isPresented: $hasFailed) {
        if problem == .noAccess, let settings = URL(string: UIApplication.openSettingsURLString) {
          Button("Open Settings") { UIApplication.shared.open(settings) }
        }
        Button("OK", role: .cancel) {}
      } message: {
        switch problem {
        case .noAccess: Text("Allow DoDo to use Apple Music in Settings.")
        case .notOnAppleMusic: Text("Apple Music doesn't have these songs in your country.")
        case nil: Text("Check your connection, your Apple Music subscription, and that Sync Library is on in Settings > Apps > Music.")
        }
      }
    }
  }

  private func saveButton(_ songs: [EpisodeSong]) -> some View {
    Button {
      saving = .working
      Task {
        do {
          try await SongPlaylist.save(songs, for: show)
          saving = .done
        } catch {
          problem = error as? SongPlaylist.Problem
          hasFailed = true
          saving = .ready
        }
      }
    } label: {
      switch saving {
      case .ready: Label("Save as Apple Music Playlist", systemImage: "music.note.list")
      case .working: Label("Saving…", systemImage: "music.note.list")
      case .done: Label("Saved to Apple Music", systemImage: "checkmark")
      }
    }
    .disabled(saving != .ready)
  }
}
#endif
