//
//  AnalysisEntry.swift
//  PodcastAnalyzer
//
//  Row data for AnalysisView: transcripts and AI analyses merged into one
//  entry per episode, plus the navigation routes each row needs.
//

import Foundation

struct AnalysisEntry {
  let podcastTitle: String
  let episodeTitle: String
  var transcriptDate: Date?
  var analysis: EpisodeAIAnalysis?

  var updatedAt: Date {
    max(analysis?.updatedAt ?? .distantPast, transcriptDate ?? .distantPast)
  }

  /// Transcripts and analyses merged by episode key.
  ///
  /// Analysis rows must carry content — same rule the episode-row sparkles
  /// badge uses (EpisodeStatusChecker.hasAIAnalysis). Q&A-only rows are legit
  /// (the card shows a Q&A badge). Rows with neither come from a Q&A save
  /// whose encode failed or a partially-synced CloudKit record, and would
  /// list an episode that visibly "has no analysis".
  ///
  /// `analyses` must be sorted newest-first so the first content row per key wins.
  static func merge(
    transcripts: [EpisodeTranscriptModel], analyses: [EpisodeAIAnalysis]
  ) -> [AnalysisEntry] {
    var byKey: [String: AnalysisEntry] = [:]
    for transcript in transcripts {
      guard let parsed = EpisodeKeyUtils.parseKey(transcript.episodeId) else { continue }
      byKey[transcript.episodeId] = AnalysisEntry(
        podcastTitle: parsed.podcastTitle, episodeTitle: parsed.episodeTitle,
        transcriptDate: transcript.generatedAt)
    }
    for analysis in analyses where analysis.hasAnalysis || !(analysis.qaHistoryJSON ?? "").isEmpty {
      let key = EpisodeKeyUtils.makeKey(
        podcastTitle: analysis.podcastTitle, episodeTitle: analysis.episodeTitle)
      guard byKey[key]?.analysis == nil else { continue }
      byKey[key, default: AnalysisEntry(
        podcastTitle: analysis.podcastTitle, episodeTitle: analysis.episodeTitle
      )].analysis = analysis
    }
    return Array(byKey.values)
  }
}

// MARK: - Row

struct AnalysisRow: Identifiable {
  let entry: AnalysisEntry
  let artworkURL: String?
  let aiRoute: EpisodeAIAnalysisRoute
  let transcriptRoute: EpisodeTranscriptRoute
  let detailRoute: EpisodeDetailRoute

  var id: String {
    EpisodeKeyUtils.makeKey(podcastTitle: entry.podcastTitle, episodeTitle: entry.episodeTitle)
  }

  /// Builds every route for the given entries in one pass, fetching from each
  /// show only the episodes its entries name.
  static func make(
    for entries: [AnalysisEntry], podcastByTitle: [String: PodcastInfoModel]
  ) -> [AnalysisRow] {
    let episodesByShow = Dictionary(grouping: entries, by: \.podcastTitle).reduce(
      into: [String: [PodcastEpisodeInfo]]()
    ) { result, show in
      result[show.key] = podcastByTitle[show.key]?
        .episodes(titled: Set(show.value.map(\.episodeTitle)))
    }
    return entries.map { entry in
      let podcast = podcastByTitle[entry.podcastTitle]
      let episode = enrichedEpisode(for: entry, among: episodesByShow[entry.podcastTitle] ?? [])
      let fallback = podcast?.imageURL
      let language = podcast?.feedLanguage
      return AnalysisRow(
        entry: entry,
        artworkURL: episode.imageURL ?? fallback,
        aiRoute: EpisodeAIAnalysisRoute(
          episode: episode, podcastTitle: entry.podcastTitle, fallbackImageURL: fallback,
          podcastLanguage: language, zoomsFromSource: true),
        transcriptRoute: EpisodeTranscriptRoute(
          episode: episode, podcastTitle: entry.podcastTitle, fallbackImageURL: fallback,
          podcastLanguage: language),
        detailRoute: EpisodeDetailRoute(
          episode: episode, podcastTitle: entry.podcastTitle, fallbackImageURL: fallback,
          podcastLanguage: language)
      )
    }
  }

  /// Returns the stored `PodcastEpisodeInfo` (with description, pubDate,
  /// duration, etc.) when available, preferring the analyzed audio file among
  /// episodes that share a title. Falls back to a minimal stub if the show was
  /// never cached or the episode is gone from the feed — without this,
  /// EpisodeDetailView's summary is blank.
  private static func enrichedEpisode(
    for entry: AnalysisEntry, among episodes: [PodcastEpisodeInfo]
  ) -> PodcastEpisodeInfo {
    let audioURL = entry.analysis?.episodeAudioURL ?? ""
    let storedAudioURL = audioURL.isEmpty ? nil : audioURL
    let sameTitle = episodes.filter { $0.title == entry.episodeTitle }
    if let match = sameTitle.first(where: { $0.audioURL == storedAudioURL }) ?? sameTitle.first {
      return match
    }
    return PodcastEpisodeInfo(
      title: entry.episodeTitle,
      audioURL: storedAudioURL
    )
  }
}
