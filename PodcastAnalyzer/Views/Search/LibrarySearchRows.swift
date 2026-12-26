//
//  LibrarySearchRows.swift
//  PodcastAnalyzer
//
//  Search result rows for the Library tab: a subscribed podcast and a
//  matching episode. Rows are plain buttons — the parent decides how to
//  navigate (SearchView dismisses the tab-bar search keyboard before
//  pushing; see PodcastSearchView.navigate).
//

import SwiftData
import SwiftUI

struct LibraryPodcastRow: View {
    let podcastModel: PodcastInfoModel
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                CachedArtworkImage(urlString: podcastModel.imageURL, size: 56, cornerRadius: 8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(podcastModel.title)
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .lineLimit(1)

                    Text("Show · \(podcastModel.episodeCount) episodes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "checkmark")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Subscribed")
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct LibraryEpisodeRow: View {
    let episode: PodcastEpisodeInfo
    let podcastTitle: String
    let podcastImageURL: String
    let onPlay: () -> Void
    let onOpen: () -> Void

    /// What is saved for this episode, so the play button shows the time left.
    @Query private var saved: [EpisodeDownloadModel]

    init(
        episode: PodcastEpisodeInfo,
        podcastTitle: String,
        podcastImageURL: String,
        onPlay: @escaping () -> Void,
        onOpen: @escaping () -> Void
    ) {
        self.episode = episode
        self.podcastTitle = podcastTitle
        self.podcastImageURL = podcastImageURL
        self.onPlay = onPlay
        self.onOpen = onOpen
        let key = EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episode.title)
        _saved = Query(filter: #Predicate { $0.id == key })
    }

    private var knownDuration: TimeInterval? {
        if let measured = saved.first?.duration, measured > 0 { return measured }
        return episode.duration.map(TimeInterval.init)
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                CachedArtworkImage(urlString: episode.imageURL ?? podcastImageURL, size: 56, cornerRadius: 8)

                VStack(alignment: .leading, spacing: 4) {
                    EpisodeMetadataLine(podcastTitle: podcastTitle, date: episode.pubDate)

                    Text(episode.title)
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                LivePlaybackButton(
                    episodeTitle: episode.title,
                    podcastTitle: podcastTitle,
                    duration: knownDuration,
                    lastPlaybackPosition: saved.first?.lastPlaybackPosition ?? 0,
                    playbackProgress: saved.first?.progress ?? 0,
                    isCompleted: saved.first?.isCompleted ?? false,
                    onPlay: onPlay,
                    isDisabled: episode.audioURL == nil
                )
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
