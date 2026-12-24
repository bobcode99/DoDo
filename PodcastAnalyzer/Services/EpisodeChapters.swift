//
//  EpisodeChapters.swift
//  PodcastAnalyzer
//
//  Finds an episode's chapters: in the audio file, in the feed's chapters
//  file, or as timestamped lines in the show notes.
//

import AVFoundation
import Foundation
import OSLog

nonisolated struct EpisodeChapter: Identifiable, Equatable, Sendable {
  let start: TimeInterval
  let title: String

  var id: TimeInterval { start }
}

nonisolated extension [EpisodeChapter] {
  /// The chapter playing at `time`; nil before the first one starts.
  func chapter(at time: TimeInterval) -> EpisodeChapter? {
    last { $0.start <= time }
  }
}

nonisolated enum EpisodeChapters {
  private static let logger = Logger(subsystem: "com.podcast.analyzer", category: "EpisodeChapters")

  /// The first source with a usable list wins. The file comes first because
  /// ads inserted at download time shift the audio, and only its own chapters
  /// shift with it.
  @concurrent
  static func load(
    from asset: AVURLAsset, chaptersURL: String?, showNotes: String?, duration: TimeInterval
  ) async -> [EpisodeChapter] {
    let embedded = await embedded(in: asset)
    if !embedded.isEmpty { return embedded }
    if let chaptersURL, let url = URL(string: chaptersURL) {
      let published = await published(at: url)
      if !published.isEmpty { return published }
    }
    return inShowNotes(showNotes ?? "", duration: duration)
  }

  // MARK: - Audio file

  static func embedded(in asset: AVURLAsset) async -> [EpisodeChapter] {
    do {
      let locales = try await asset.load(.availableChapterLocales)
      guard !locales.isEmpty else { return [] }
      let groups = try await asset.loadChapterMetadataGroups(
        bestMatchingPreferredLanguages: Locale.preferredLanguages + locales.map(\.identifier))
      var chapters: [EpisodeChapter] = []
      for group in groups {
        let item = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first
        guard let title = try await item?.load(.stringValue) else { continue }
        chapters.append(EpisodeChapter(start: group.timeRange.start.seconds, title: title))
      }
      return usable(chapters)
    } catch {
      logger.info("No chapters read from the audio: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  // MARK: - Feed

  private struct ChaptersFile: Decodable {
    struct Entry: Decodable {
      let startTime: TimeInterval
      let title: String?
      /// False for an entry that only swaps the artwork.
      let toc: Bool?
    }
    let chapters: [Entry]
  }

  private static func published(at url: URL) async -> [EpisodeChapter] {
    do {
      let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15))
      return try parseChaptersFile(data)
    } catch {
      logger.info("Chapters file failed: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  static func parseChaptersFile(_ data: Data) throws -> [EpisodeChapter] {
    let file = try JSONDecoder().decode(ChaptersFile.self, from: data)
    return usable(
      file.chapters
        .filter { $0.toc != false }
        .map { EpisodeChapter(start: $0.startTime, title: $0.title ?? "") })
  }

  // MARK: - Show notes

  /// Reads "12:34 Topic" lines, however the show brackets or punctuates them.
  /// A clock time in a sentence is left alone: only a line that starts with a
  /// timestamp counts, it takes three of them, and they have to climb. Reading
  /// stops where they stop climbing, so a second list, such as a translation
  /// of the first, is not mixed in.
  static func inShowNotes(_ html: String, duration: TimeInterval) -> [EpisodeChapter] {
    let time = #"\d{1,3}[:：]\d{2}(?:[:：]\d{2})?"#
    guard html.contains(/\d[:：]\d{2}/),
      let line = try? Regex(
        #"^[^\p{L}\p{N}]{0,4}(\#(time))(?!\d)(?:\s*[-–—~～]\s*\#(time))?[\s\])）】」|｜:：\-–—~～]*(.+)$"#,
        as: (Substring, Substring, Substring).self)
    else { return [] }

    let text = html
      .replacing(/(?i)<br\s*\/?>|<\/(?:p|li|div|h[1-6]|tr)>/, with: "\n")
      .replacing(/<[^>]+>/, with: "")
    var chapters: [EpisodeChapter] = []
    for rawLine in SRTParser.decodeHTMLEntities(text).split(whereSeparator: \.isNewline) {
      guard let match = rawLine.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: line),
        let start = TimestampUtils.parseToSeconds(String(match.output.1).replacing("：", with: ":"))
      else { continue }
      if let last = chapters.last, start <= last.start { break }
      if duration > 0, start >= duration { break }
      chapters.append(EpisodeChapter(start: start, title: String(match.output.2)))
    }
    return chapters.count >= 3 ? usable(chapters) : []
  }

  /// One chapter is the whole episode under another name, so it isn't a list.
  private static func usable(_ chapters: [EpisodeChapter]) -> [EpisodeChapter] {
    var seen: Set<TimeInterval> = []
    let kept = chapters
      .map { EpisodeChapter(start: $0.start, title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines)) }
      .filter { $0.start.isFinite && $0.start >= 0 && !$0.title.isEmpty && seen.insert($0.start).inserted }
      .sorted { $0.start < $1.start }
    return kept.count >= 2 ? kept : []
  }
}
