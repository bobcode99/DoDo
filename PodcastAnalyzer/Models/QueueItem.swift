//
//  QueueItem.swift
//  PodcastAnalyzer
//
//  What Up Next holds: podcast episodes and Apple Music songs, in one order.
//

import Foundation
import MusicKit

/// A song in the queue. The whole `Song` is kept because it carries the play
/// parameters, so starting it needs no catalog lookup.
nonisolated struct QueuedSong: Identifiable, Codable, Sendable, Equatable {
  /// Not the song's own id: the same song can be queued twice.
  let id: UUID
  let song: Song

  init(_ song: Song) {
    id = UUID()
    self.song = song
  }

  var title: String { song.title }
  var artist: String { song.artistName }
  var duration: TimeInterval { song.duration ?? 0 }
  /// Nil for a cover only the Music library has: its URL isn't a web address.
  var imageURL: String? {
    guard let url = song.artwork?.url(width: 600, height: 600), url.scheme == "https" else { return nil }
    return url.absoluteString
  }
}

nonisolated enum QueueItem: Identifiable, Sendable, Equatable {
  case episode(PlaybackEpisode)
  case song(QueuedSong)

  var id: String {
    switch self {
    case .episode(let episode): episode.id
    case .song(let song): song.id.uuidString
    }
  }

  var title: String {
    switch self {
    case .episode(let episode): episode.title
    case .song(let song): song.title
    }
  }

  /// The show, or the artist.
  var subtitle: String {
    switch self {
    case .episode(let episode): episode.podcastTitle
    case .song(let song): song.artist
    }
  }

  var imageURL: String? {
    switch self {
    case .episode(let episode): episode.imageURL
    case .song(let song): song.imageURL
    }
  }

  var episode: PlaybackEpisode? {
    if case .episode(let episode) = self { episode } else { nil }
  }
}

/// Where a song sat in the queue. Songs are stored apart from the episodes:
/// those rows sync to other devices and the watch, which only play episodes.
nonisolated struct QueuedSongSlot: Codable, Sendable, Equatable {
  let position: Int
  let song: QueuedSong

  private static let key = "queuedSongs"

  static func slots(in queue: [QueueItem]) -> [QueuedSongSlot] {
    queue.enumerated().compactMap { position, item in
      if case .song(let song) = item { QueuedSongSlot(position: position, song: song) } else { nil }
    }
  }

  /// `episodes` with each song back at its place, or at the end once the
  /// queue has become shorter than that.
  static func merge(_ slots: [QueuedSongSlot], into episodes: [PlaybackEpisode]) -> [QueueItem] {
    var queue = episodes.map(QueueItem.episode)
    for slot in slots.sorted(by: { $0.position < $1.position }) {
      queue.insert(.song(slot.song), at: min(slot.position, queue.count))
    }
    return queue
  }

  static func save(_ slots: [QueuedSongSlot]) {
    UserDefaults.standard.set(slots.isEmpty ? nil : try? JSONEncoder().encode(slots), forKey: key)
  }

  static func load() -> [QueuedSongSlot] {
    guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
    return (try? JSONDecoder().decode([QueuedSongSlot].self, from: data)) ?? []
  }
}
