#if os(iOS)
import Foundation
import MusicKit

/// Keeps one Apple Music playlist per show, with the songs found in its episodes.
nonisolated enum SongPlaylist {
  private struct Saved: Codable {
    let id: MusicItemID
    /// Every song ever added, so one the user took out isn't put back.
    var songIDs: Set<MusicItemID>
  }

  enum Problem: Error {
    case noAccess
    case notOnAppleMusic
  }

  private static let defaultsKey = "songPlaylists"

  /// Makes the show's playlist, or adds what it doesn't have yet.
  @concurrent
  static func save(_ songs: [EpisodeSong], for show: String) async throws {
    guard await MusicAuthorization.request() == .authorized else { throw Problem.noAccess }
    let ids = songs.compactMap { appleMusicID(in: $0.url) }
    var playlists = stored()

    if var saved = playlists[show], let playlist = try await playlist(saved.id) {
      for song in try await catalogSongs(ids.filter { !saved.songIDs.contains($0) }) {
        try await MusicLibrary.shared.add(song, to: playlist)
        saved.songIDs.insert(song.id)
        playlists[show] = saved
        store(playlists)
      }
    } else {
      let found = try await catalogSongs(ids)
      guard !found.isEmpty else { throw Problem.notOnAppleMusic }
      let playlist = try await MusicLibrary.shared.createPlaylist(name: show, items: found)
      playlists[show] = Saved(id: playlist.id, songIDs: Set(found.map(\.id)))
      store(playlists)
    }
  }

  /// Shazam links to a song inside its album: `…/album/name/123?i=456`.
  static func appleMusicID(in url: URL) -> MusicItemID? {
    guard url.host() == "music.apple.com" else { return nil }
    let song = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "i" }?.value
    return (song ?? (url.pathComponents.contains("song") ? url.lastPathComponent : nil)).map { MusicItemID($0) }
  }

  /// In the order given. Leaves out what this country's Apple Music doesn't have.
  private static func catalogSongs(_ ids: [MusicItemID]) async throws -> [Song] {
    var found: [MusicItemID: Song] = [:]
    // Apple Music answers for at most 300 songs at once.
    for start in stride(from: 0, to: ids.count, by: 300) {
      let request = MusicCatalogResourceRequest<Song>(
        matching: \.id, memberOf: Array(ids[start..<min(start + 300, ids.count)]))
      for song in try await request.response().items { found[song.id] = song }
    }
    return ids.compactMap { found[$0] }
  }

  /// Nil when the user has deleted it.
  private static func playlist(_ id: MusicItemID) async throws -> Playlist? {
    var request = MusicLibraryRequest<Playlist>()
    request.filter(matching: \.id, equalTo: id)
    return try await request.response().items.first
  }

  private static func stored() -> [String: Saved] {
    let data = UserDefaults.standard.data(forKey: defaultsKey)
    return data.flatMap { try? JSONDecoder().decode([String: Saved].self, from: $0) } ?? [:]
  }

  private static func store(_ playlists: [String: Saved]) {
    UserDefaults.standard.set(try? JSONEncoder().encode(playlists), forKey: defaultsKey)
  }
}
#endif
