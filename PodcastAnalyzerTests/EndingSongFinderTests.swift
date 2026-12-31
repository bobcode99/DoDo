//
//  EndingSongFinderTests.swift
//  PodcastAnalyzerTests
//
//  What doesn't need Shazam: where the samples lie, and that an answer,
//  "no song" included, is kept so the episode isn't checked twice.
//

import Foundation
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Ending song")
struct EndingSongFinderTests {
  @Test("Samples lie 3.5, 2.25 and 1 minute before the end, and never before the start")
  func samplePositions() {
    #expect(EndingSongFinder.samplePositions(length: 1000, sampleRate: 1) == [790, 865, 940])
    #expect(EndingSongFinder.samplePositions(length: 100, sampleRate: 1) == [40])
    #expect(EndingSongFinder.samplePositions(length: 30, sampleRate: 1).isEmpty)
  }

  @Test("A song and \"no song\" are both remembered; an unchecked episode is neither")
  func storage() throws {
    let previous = UserDefaults.standard.data(forKey: "endingSongs")
    defer { UserDefaults.standard.set(previous, forKey: "endingSongs") }
    let song = EndingSong(
      title: "Song", artist: "Artist", url: try #require(URL(string: "https://music.apple.com/tw/song/1")))
    EndingSongFinder.save([song], for: "A")
    EndingSongFinder.save([], for: "B")
    #expect(EndingSongFinder.saved(for: "A") == [song])
    #expect(EndingSongFinder.saved(for: "B")?.isEmpty == true)
    #expect(EndingSongFinder.saved(for: "C") == nil)
  }
}
