#if os(iOS)
import SwiftUI

/// On the episode page: finds the songs in the episode, then lists them.
struct EpisodeSongRows: View {
  let viewModel: EpisodeDetailViewModel
  let audioURL: URL

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @State private var isShowingAllSongs = false

  private var finder: SongFinder { .shared }

  private var episodeID: String {
    EpisodeKeyUtils.makeKey(podcastTitle: viewModel.podcastTitle, episodeTitle: viewModel.title)
  }

  private var localFile: URL? { viewModel.localAudioPath.map { URL(filePath: $0) } }

  private var songs: [EpisodeSong] {
    if case .searching(_, let songs) = finder.status(for: episodeID) { return songs }
    return finder.findings(for: episodeID)?.songs ?? []
  }

  var body: some View {
    ForEach(songs) { song in
      Divider().padding(.leading, 52)
      songRow(song)
    }
    // Once the whole episode is checked and has songs, there is nothing left to offer.
    if showsSearchRow {
      Divider().padding(.leading, 52)
      searchRow
    }
    if !songs.isEmpty {
      Divider().padding(.leading, 52)
      Button { isShowingAllSongs = true } label: {
        NavRowLabel(
          icon: "music.note.list", tint: .pink, title: "Songs from This Show", subtitle: "Save them as a playlist")
      }
      .buttonStyle(.plain)
      .sheet(isPresented: $isShowingAllSongs) { ShowSongsView(show: viewModel.podcastTitle) }
    }
  }

  private func songRow(_ song: EpisodeSong) -> some View {
    // Side by side, the largest text sizes leave the title a letter or two a line.
    let layout = dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    return layout {
      Link(destination: song.url) {
        NavRowLabel(
          icon: "music.note", tint: .pink, title: "\(song.title)", subtitle: "\(song.artist)",
          artworkURL: song.artworkURL, showsChevron: false)
      }
      .accessibilityHint("Opens Apple Music")

      if let time = song.time {
        Button {
          viewModel.playAction(at: time)
        } label: {
          Label(Formatters.formatPlaybackTime(time), systemImage: "play.fill")
            .font(.caption.weight(.medium).monospacedDigit())
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary, in: .capsule)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .accessibilityLabel("Play from \(Formatters.formatPlaybackTime(time))")
        .padding(.trailing, 14)
      }
    }
    .buttonStyle(.plain)
  }

  private var showsSearchRow: Bool {
    guard finder.status(for: episodeID) == nil, let findings = finder.findings(for: episodeID) else { return true }
    return findings.songs.isEmpty || canCheckMore || findings.isUnfinished == true
  }

  /// The end was checked before the download; now the rest can be too.
  private var canCheckMore: Bool {
    finder.findings(for: episodeID)?.coversWholeEpisode == false && localFile != nil
  }

  private var searchRow: some View {
    Button {
      if isSearching {
        finder.stop(episodeID: episodeID)
      } else {
        finder.search(
          episodeID: episodeID, audioURL: audioURL, localFile: localFile,
          duration: viewModel.knownDuration > 0 ? viewModel.knownDuration : nil)
      }
    } label: {
      NavRowLabel(
        icon: isSearching ? "stop.fill" : "music.note", tint: .pink,
        title: isSearching ? "Finding Songs…" : "Find Songs", subtitle: subtitle, showsChevron: false)
    }
    .buttonStyle(.plain)
    .accessibilityHint(isSearching ? "Stops the search" : "")
  }

  private var isSearching: Bool {
    if case .searching = finder.status(for: episodeID) { true } else { false }
  }

  private var subtitle: LocalizedStringKey {
    switch finder.status(for: episodeID) {
    case .searching(let progress, _): "\(Int(progress * 100))% · tap to stop"
    case .failed: "Couldn't check. Try again, or download the episode first."
    case nil:
      if finder.findings(for: episodeID)?.isUnfinished == true {
        "Not finished. Tap to check again."
      } else if canCheckMore {
        "Only the end was checked. Check the whole episode."
      } else if finder.findings(for: episodeID) != nil {
        localFile == nil ? "None at the end. Download to check the whole episode." : "No song found"
      } else {
        localFile == nil ? "Checks the last few minutes. Download to check it all." : "Checks the whole episode with Shazam"
      }
    }
  }
}
#endif
