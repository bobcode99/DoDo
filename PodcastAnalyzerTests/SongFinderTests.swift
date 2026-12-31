//
//  SongFinderTests.swift
//  PodcastAnalyzerTests
//
//  What doesn't need Shazam: where the samples lie, how repeated matches
//  become one song, and that an answer, "no song" included, is kept.
//

import Foundation
import MusicKit
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Finding songs in an episode")
struct SongFinderTests {
  private func song(_ title: String, at time: TimeInterval?) throws -> EpisodeSong {
    EpisodeSong(
      title: title, artist: "Artist",
      url: try #require(URL(string: "https://music.apple.com/tw/song/\(title)")), time: time)
  }

  @Test("Samples run from the end to the start, and never before it")
  func sampleTimes() {
    #expect(SongFinder.sampleTimes(length: 100) == [88, 58, 28])
    #expect(SongFinder.sampleTimes(length: 12) == [0])
    #expect(SongFinder.sampleTimes(length: 5).isEmpty)
  }

  @Test("A song heard in several samples is one entry, at its earliest time")
  func merge() throws {
    var songs = SongFinder.merge(try song("End", at: 3000), into: [])
    songs = SongFinder.merge(try song("End", at: 2970), into: songs)
    songs = SongFinder.merge(try song("Middle", at: 1200), into: songs)
    #expect(songs.map(\.title) == ["Middle", "End"])
    #expect(songs.map(\.time) == [1200, 2970])
  }

  @Test("A song's start is traced back, at most to the sample before")
  func songStart() {
    #expect(SongFinder.songStart(sampleAt: 100, matchOffset: 10) == 90)
    // Joined in the middle of the song, not at its beginning.
    #expect(SongFinder.songStart(sampleAt: 100, matchOffset: 60) == 70)
    // Began before the part of the episode that was downloaded.
    #expect(SongFinder.songStart(sampleAt: 20, matchOffset: 95) == -75)
  }

  @Test("\"No song\" is remembered, and an unchecked episode isn't mistaken for it")
  func storage() throws {
    let finder = SongFinder.shared
    let id = "SongFinderTests"
    defer { finder.save(nil, for: id) }
    #expect(finder.findings(for: id) == nil)
    finder.save(SongFinder.Findings(songs: [], coversWholeEpisode: false), for: id)
    #expect(finder.findings(for: id)?.songs.isEmpty == true)
    #expect(finder.findings(for: id)?.coversWholeEpisode == false)
  }

  @Test("A show's songs come from its own episodes, newest number first")
  func showSongs() throws {
    let finder = SongFinder.shared
    let ids = [("Song Show", "EP9"), ("Song Show", "EP10"), ("Song Show", "EP11"), ("Song Show 2", "EP1")]
      .map { EpisodeKeyUtils.makeKey(podcastTitle: $0.0, episodeTitle: $0.1) }
    defer { ids.forEach { finder.save(nil, for: $0) } }
    for id in ids { finder.save(.init(songs: [try song("One", at: 1)], coversWholeEpisode: true), for: id) }
    finder.save(.init(songs: [], coversWholeEpisode: true), for: ids[2])
    #expect(finder.songs(inShow: "Song Show").map(\.title) == ["EP10", "EP9"])
  }

  #if os(iOS)
  @Test("The song's number is read from Shazam's link to its album")
  func appleMusicID() throws {
    func id(_ link: String) throws -> String? {
      SongPlaylist.appleMusicID(in: try #require(URL(string: link)))?.rawValue
    }
    #expect(try id("https://music.apple.com/tw/album/youll-see/6828398624?i=6828398625&l=en-GB") == "6828398625")
    #expect(try id("https://music.apple.com/tw/song/name/123") == "123")
    #expect(try id("https://music.apple.com/tw/album/name/123") == nil)
    #expect(try id("https://www.shazam.com/track/123?i=5") == nil)
  }
  #endif

  @Test("Stopping takes effect at once, and stays so")
  func stop() async throws {
    let finder = SongFinder.shared
    let id = "SongFinderTests.stop"
    let audio = try #require(URL(string: "https://example.invalid/episode.mp3"))
    finder.search(episodeID: id, audioURL: audio, localFile: nil, duration: nil)
    #expect(finder.status(for: id) == .searching(0, []))
    finder.stop(episodeID: id)
    #expect(finder.status(for: id) == nil)
    try await Task.sleep(for: .milliseconds(300))
    #expect(finder.status(for: id) == nil)
    #expect(finder.findings(for: id) == nil)
  }
}
