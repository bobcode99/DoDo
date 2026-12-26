//
//  LibrarySearchFilter.swift
//  PodcastAnalyzer
//
//  Library-tab matching, kept free of views and SwiftData so it can be tested
//  with plain PodcastInfo values.
//

import Foundation

/// An episode from a subscribed show that matched the library search.
struct LibrarySearchEpisode {
    let episode: PodcastEpisodeInfo
    let podcastTitle: String
    let podcastImageURL: String
    let podcastLanguage: String

    /// Nil without audio.
    var playbackEpisode: PlaybackEpisode? {
        guard let audioURL = episode.audioURL else { return nil }
        return PlaybackEpisode(
            id: EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episode.title),
            title: episode.title,
            podcastTitle: podcastTitle,
            audioURL: audioURL,
            imageURL: episode.imageURL ?? podcastImageURL,
            episodeDescription: episode.podcastEpisodeDescription,
            pubDate: episode.pubDate,
            duration: episode.duration,
            guid: episode.guid
        )
    }
}

enum LibrarySearchFilter {
    /// Episodes whose title or description contains `query`, in show order.
    /// This runs on every keystroke, so the caller passes only the episodes the
    /// store already matched, not whole catalogs.
    static func episodes(in shows: [PodcastInfo], matching query: String) -> [LibrarySearchEpisode] {
        guard !query.isEmpty else { return [] }
        return shows.flatMap { info in
            info.episodes
                .filter { episode in
                    episode.title.localizedStandardContains(query) ||
                    (episode.podcastEpisodeDescription?.localizedStandardContains(query) ?? false)
                }
                .map { episode in
                    LibrarySearchEpisode(
                        episode: episode,
                        podcastTitle: info.title,
                        podcastImageURL: info.imageURL,
                        podcastLanguage: info.language
                    )
                }
        }
    }
}
