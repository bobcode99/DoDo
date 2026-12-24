//
//  TranscriptIngestTests.swift
//  PodcastAnalyzerTests
//
//  What gets into the transcript store, and what counts as a transcript.
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Transcript ingestion")
struct TranscriptIngestTests {

  private let crlfSRT = "\u{FEFF}1\r\n00:00:00,000 --> 00:00:02,000\r\n今天聊總體\r\n\r\n"
    + "2\r\n00:00:02,000 --> 00:00:04,000\r\n經濟的問題\r\n\r\n"

  private func makeStore() throws -> (TranscriptStore, ModelContainer) {
    let container = try ModelContainer(
      for: EpisodeTranscriptModel.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    let store = TranscriptStore()
    store.setModelContainer(container)
    return (store, container)
  }

  @Test("CRLF files parse, byte order mark included")
  func parsesCRLF() {
    let segments = SRTParser.parseSegments(from: crlfSRT)
    #expect(segments.map(\.text) == ["今天聊總體", "經濟的問題"])
  }

  @Test("Big5 and UTF-16 subtitle files are read")
  func decodesLegacyEncodings() throws {
    let text = "1\r\n00:00:00,000 --> 00:00:02,000\r\n今天我們來聊台股與總體經濟。\r\n"
    let big5 = String.Encoding(
      rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.big5.rawValue)))
    #expect(SRTParser.decodeText(try #require(text.data(using: big5))) == text)
    #expect(SRTParser.decodeText(try #require(text.data(using: .utf16))) == text)
  }

  @Test("Content with no cues is refused and leaves the stored transcript alone")
  func refusesEmptyTranscript() throws {
    let (store, container) = try makeStore()
    defer { _ = container }
    try store.saveTranscript(srtContent: crlfSRT, episodeTitle: "E", podcastTitle: "P", source: "rss")

    #expect(throws: (any Error).self) {
      try store.saveTranscript(
        srtContent: "<html><body>Not found</body></html>", episodeTitle: "E", podcastTitle: "P",
        source: "rss")
    }
    #expect(store.loadSegments(episodeTitle: "E", podcastTitle: "P")?.count == 2)
  }

  @Test("A row saved with no segments counts as no transcript")
  func emptyRowIsNoTranscript() throws {
    let (store, container) = try makeStore()
    defer { _ = container }
    let file = TranscriptStore.TranscriptExportFile(
      podcastTitle: "P", episodeTitle: "E", source: "rss", segmentsJSON: "[]", generatedAt: .now)
    try store.importShareFile(data: JSONEncoder().encode(file))

    #expect(store.exists(episodeTitle: "E", podcastTitle: "P") == false)
    #expect(store.existingEpisodeIds().isEmpty)
    #expect(store.loadSegments(episodeTitle: "E", podcastTitle: "P") == nil)
  }

  @Test("The search column finds a Chinese phrase that runs across two cues")
  func searchColumnSpansCues() throws {
    let (store, container) = try makeStore()
    defer { _ = container }
    try store.saveTranscript(srtContent: crlfSRT, episodeTitle: "E", podcastTitle: "P", source: "local")

    #expect(store.episodeIds(containing: "總體經濟") == [EpisodeKeyUtils.makeKey(podcastTitle: "P", episodeTitle: "E")])
    #expect(store.episodeIds(containing: "匯率").isEmpty)
  }

  @Test("A half-downloaded Whisper model folder is not a model")
  func incompleteModelFolder() throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let model = root.appending(path: "openai_whisper-small")
    try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    #expect(WhisperModelManager.isModelComplete(at: model))
    try Data().write(to: WhisperModelManager.incompleteMarker(for: model))
    #expect(WhisperModelManager.isModelComplete(at: model) == false)
  }
}
