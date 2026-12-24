//
//  TranscriptSearchViewModel.swift
//  PodcastAnalyzer
//
//  ViewModel for cross-podcast transcript search (Phase 1).
//  A query on the stored plain text picks the transcripts worth decoding.
//

import Observation
import Foundation

// MARK: - Result Types

struct TranscriptSearchResult: Identifiable, Sendable {
    /// Unique ID composed of podcast title + episode ID, separated by U+001F (unit separator).
    let id: String
    let episode: PodcastEpisodeInfo
    let podcastTitle: String
    let podcastImageURL: String
    let podcastLanguage: String
    let matchCount: Int
    /// Up to 3 representative matches shown as snippets in the results list.
    let snippets: [TranscriptMatch]
}

struct TranscriptMatch: Identifiable, Sendable {
    /// The matched sentence's id.
    let id: Int
    let timestamp: TimeInterval
    let text: String
}

// MARK: - ViewModel

@MainActor @Observable
final class TranscriptSearchViewModel {

    // MARK: Observable state

    /// All results from the last search, unfiltered.
    private var allResults: [TranscriptSearchResult] = []
    /// Results filtered by `selectedPodcastFilter` for display.
    var results: [TranscriptSearchResult] {
        guard let filter = selectedPodcastFilter else { return allResults }
        return allResults.filter { $0.podcastTitle == filter }
    }
    var isSearching = false
    /// When non-nil, filters results to the named podcast.
    var selectedPodcastFilter: String?

    // MARK: Search

    /// Searches the transcripts of the given shows.
    func performSearch(query: String, podcasts: [PodcastInfoModel]) async {
        guard !query.isEmpty else {
            allResults = []
            return
        }

        isSearching = true
        defer { isSearching = false }

        let hits = Dictionary(
            grouping: TranscriptStore.shared.episodeIds(containing: query).compactMap(EpisodeKeyUtils.parseKey),
            by: \.podcastTitle
        )
        var found: [TranscriptSearchResult] = []

        for podcast in podcasts {
            guard let keys = hits[podcast.title] else { continue }
            let info = podcast.podcastInfo(with: podcast.episodes(titled: Set(keys.map(\.episodeTitle))))

            for episode in info.episodes {
                // Decoding is on the main actor: let typing and scrolling in between
                // episodes, and stop as soon as the query changes.
                await Task.yield()
                guard !Task.isCancelled else { return }
                if let result = Self.result(for: episode, in: info, query: query) {
                    found.append(result)
                }
            }
        }

        // Most matches first.
        allResults = found.sorted { $0.matchCount > $1.matchCount }
    }

    /// Matches whole sentences, as the in-transcript search does, so a phrase
    /// that wraps onto the next cue is found.
    private static func result(
        for episode: PodcastEpisodeInfo, in podcast: PodcastInfo, query: String
    ) -> TranscriptSearchResult? {
        guard let segments = TranscriptStore.shared.loadSegments(
            episodeTitle: episode.title, podcastTitle: podcast.title
        ) else { return nil }

        let matches = TranscriptGrouping.groupIntoSentences(segments)
            .filter { $0.text.localizedStandardContains(query) }
        guard !matches.isEmpty else { return nil }

        return TranscriptSearchResult(
            id: "\(podcast.title)\u{1F}\(episode.id)",
            episode: episode,
            podcastTitle: podcast.title,
            podcastImageURL: podcast.imageURL,
            podcastLanguage: podcast.language,
            matchCount: matches.count,
            snippets: matches.prefix(3).map {
                TranscriptMatch(id: $0.id, timestamp: $0.startTime, text: $0.text)
            }
        )
    }
}
