import SwiftUI

struct PlayerEpisodeInfoView: View {
    var viewModel: ExpandedPlayerViewModel
    /// With a small cover, above the transcript.
    var isCompact = false
    let onNavigateToEpisodeDetail: () -> Void
    let onOpenTranscript: () -> Void
    let onNavigateToPodcast: () -> Void

    var body: some View {
        // Left-aligned title block with the overflow menu on the trailing edge —
        // the arrangement Apple Podcasts and Spotify both use. The old centered
        // column needed a 44pt leading pad to fake optical centering against the
        // menu button, which broke as soon as the title wrapped or the width
        // changed.
        VStack(alignment: .leading, spacing: 6) {
            if !isCompact, let date = viewModel.episodeDate {
                Text(Formatters.formatDate(date))
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
            }

            HStack(alignment: .center, spacing: 12) {
                if isCompact {
                    CachedArtworkImage(urlString: viewModel.imageURL?.absoluteString, size: 48)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    MarqueeText(
                        text: viewModel.episodeTitle,
                        font: isCompact ? .headline : .title3,
                        fontWeight: .bold,
                        alignment: .leading
                    )
                    .foregroundStyle(.primary)

                    // A show played from the charts isn't stored, so it has no
                    // page to open.
                    if viewModel.podcastModel == nil {
                        showName
                    } else {
                        Button(action: onNavigateToPodcast) {
                            showName
                                .padding(.vertical, 12)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, -12)
                    }
                }

                Spacer(minLength: 0)

                if viewModel.currentEpisode != nil { menu }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 32)
    }

    private var menu: some View {
        Menu {
            EpisodeMenuActions(
                isStarred: viewModel.isStarred,
                isCompleted: viewModel.isCompleted,
                downloadState: viewModel.downloadState,
                audioURL: viewModel.audioURL,
                onToggleStar: viewModel.toggleStar,
                onTogglePlayed: viewModel.togglePlayed,
                onDownload: viewModel.startDownload,
                onCancelDownload: viewModel.cancelDownload,
                onDeleteDownload: viewModel.deleteDownload,
                onShare: viewModel.shareEpisode
            )
            Section {
                Button("Go to Episode", systemImage: "info.circle", action: onNavigateToEpisodeDetail)
                Button("Full Transcript", systemImage: "captions.bubble", action: onOpenTranscript)
                if viewModel.podcastModel != nil {
                    Button("Go to Show", systemImage: "square.stack", action: onNavigateToPodcast)
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.system(size: 28))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .frame(width: 44, height: 44)
        .accessibilityLabel("More options")
    }

    private var showName: some View {
        Text(viewModel.podcastTitle)
            .font(.subheadline)
            .fontWeight(.medium)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}
