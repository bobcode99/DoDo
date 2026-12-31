import SwiftData
import SwiftUI

struct EpisodeDetailHeaderView: View {
    @Bindable var viewModel: EpisodeDetailViewModel
    #if os(macOS)
    @Binding var showDeleteConfirmation: Bool
    #endif
    @Environment(\.modelContext) private var modelContext
    @State private var cachedPodcastModel: PodcastInfoModel?
    @State private var browseCollectionId: String?

    // Platform-tuned sizing. macOS windows are wide; the phone-sized 80pt
    // artwork and `.subheadline` title leave the header feeling cramped.
    #if os(macOS)
    private let artworkSize: CGFloat = 160
    private let artworkCornerRadius: CGFloat = 14
    private let titleFont: Font = .title3.weight(.semibold)
    private let podcastTitleFont: Font = .subheadline
    private let metadataFont: Font = .footnote
    #else
    private let artworkSize: CGFloat = 64
    private let artworkCornerRadius: CGFloat = 10
    private let titleFont: Font = .title2.bold()
    private let podcastTitleFont: Font = .subheadline
    private let metadataFont: Font = .subheadline
    #endif

    /// Value-based navigation route built lazily.
    /// Uses the SwiftData model if available, otherwise falls back to an unsubscribed
    /// browse route so trending/unsubscribed episodes can still navigate to the show.
    private var podcastBrowseRoute: PodcastBrowseRoute? {
        if let model = cachedPodcastModel {
            return PodcastBrowseRoute(podcastModel: model)
        }
        if let collectionId = browseCollectionId {
            return PodcastBrowseRoute(
                podcastName: viewModel.podcastTitle,
                artworkURL: viewModel.imageURLString,
                artistName: "",
                collectionId: collectionId,
                applePodcastURL: nil
            )
        }
        return nil
    }

    var body: some View {
        #if os(macOS)
        macHeader
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .task { await performBrowseLookup() }
        #else
        compactHeader
            .padding(.horizontal)
            .task { await performBrowseLookup() }
        #endif
    }

    // MARK: - Compact (iOS) Header

    @ViewBuilder
    private var compactHeader: some View {
        // The title gets the full width: beside the cover, a long one broke
        // into many short lines.
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                artwork
                VStack(alignment: .leading, spacing: 4) {
                    podcastTitleLink
                    metadataRow
                }
            }
            titleView
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Wide (macOS) Header

    #if os(macOS)
    @ViewBuilder
    private var macHeader: some View {
        HStack(alignment: .top, spacing: 20) {
            artwork
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    titleView
                    podcastTitleLink
                    metadataRow
                }
                EpisodePlaybackRow(viewModel: viewModel, showDeleteConfirmation: $showDeleteConfirmation)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    #endif

    // MARK: - Pieces

    @ViewBuilder
    private var artwork: some View {
        CachedArtworkImage(
            urlString: viewModel.imageURLString,
            size: artworkSize,
            cornerRadius: artworkCornerRadius
        )
        .shadow(radius: 3, y: 2)
    }

    @ViewBuilder
    private var titleView: some View {
        if let translatedTitle = viewModel.translation.translatedEpisodeTitle {
            VStack(alignment: .leading, spacing: 4) {
                Text(translatedTitle)
                    .font(titleFont)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                DisclosureGroup("Original") {
                    Text(viewModel.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                }
                .font(.caption2)
                .foregroundStyle(.tint)
            }
        } else {
            Text(viewModel.title)
                .font(titleFont)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var podcastTitleLink: some View {
        NavigationLink(value: podcastBrowseRoute) {
            HStack(spacing: 4) {
                if let translatedTitle = viewModel.translation.translatedPodcastTitle {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(translatedTitle)
                            .font(podcastTitleFont)
                            .foregroundStyle(.tint)
                        Text(viewModel.podcastTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(viewModel.podcastTitle)
                        .font(podcastTitleFont)
                        .foregroundStyle(.tint)
                }
                Image(systemName: "chevron.right")
                    .font(podcastTitleFont.weight(.semibold))
                    .imageScale(.small)
                    .foregroundStyle(.tint)
            }
        }
        .buttonStyle(.plain)
        .disabled(podcastBrowseRoute == nil)
    }

    @ViewBuilder
    private var metadataRow: some View {
        HStack(spacing: 8) {
            if let dateString = viewModel.pubDateString {
                Text(dateString)
                    .font(metadataFont)
                    .foregroundStyle(.secondary)
            }
            EpisodeStatusIcons(
                episodeKey: EpisodeKeyUtils.makeKey(
                    podcastTitle: viewModel.podcastTitle, episodeTitle: viewModel.title),
                isStarred: viewModel.isStarred,
                downloadState: viewModel.downloadState,
                hasTranscript: viewModel.hasTranscript,
                hasAIAnalysis: viewModel.aiAnalysis.hasAIAnalysis,
                isCompleted: viewModel.isCompleted,
                isTranslating: viewModel.translation.translationStatus.isTranslating
            )
            .font(metadataFont)
        }
    }

    // MARK: - Async work

    private func performBrowseLookup() async {
        let title = viewModel.podcastTitle
        let descriptor = FetchDescriptor<PodcastInfoModel>(
            predicate: #Predicate { $0.title == title }
        )
        // Multiple rows can share a title (an old browsed row from
        // EpisodeListView.loadBrowsePodcast plus a later subscribed row from
        // HomeViewModel.subscribeToPodcast). `.first` is unordered, so it can
        // return the stale browsed copy whose `podcastInfo.episodes` was never
        // refreshed — surfacing the old episode list when the header link
        // pushes a new EpisodeListView. Prefer the subscribed, freshest row.
        if let results = try? modelContext.fetch(descriptor), !results.isEmpty {
            let best = results.max { lhs, rhs in
                if lhs.isSubscribed != rhs.isSubscribed {
                    return !lhs.isSubscribed && rhs.isSubscribed
                }
                return lhs.lastUpdated < rhs.lastUpdated
            }
            if let best {
                cachedPodcastModel = best
                return
            }
        }
        let service = ApplePodcastService()
        if let results = try? await service.searchPodcasts(term: title, limit: 5),
           let match = results.first(where: {
               $0.collectionName.lowercased() == title.lowercased()
           }) {
            browseCollectionId = String(match.collectionId)
        }
    }
}
