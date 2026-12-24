import SwiftUI

/// Play and Download, side by side on the episode page. Under each other when
/// the text is too large for one line.
struct EpisodePlaybackRow: View {
    let viewModel: EpisodeDetailViewModel
    /// Raises the page's own "Delete Download" question.
    @Binding var showDeleteConfirmation: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { buttons }
            VStack(alignment: .leading, spacing: 10) { buttons }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var buttons: some View {
        LivePlaybackButton(
            episodeTitle: viewModel.title,
            podcastTitle: viewModel.podcastTitle,
            duration: viewModel.knownDuration,
            lastPlaybackPosition: viewModel.lastPlaybackPosition,
            playbackProgress: viewModel.playbackProgress,
            isCompleted: viewModel.isCompleted,
            onPlay: { viewModel.playAction() },
            style: .iconOnly,
            isDisabled: viewModel.isPlayDisabled
        )

        EpisodeDownloadButton(viewModel: viewModel, showDeleteConfirmation: $showDeleteConfirmation)
    }
}

private struct EpisodeDownloadButton: View {
    let viewModel: EpisodeDetailViewModel
    @Binding var showDeleteConfirmation: Bool

    var body: some View {
        content
            .labelStyle(.titleAndIcon)
            .buttonStyle(.plain)
            // Sized like the play button next to it.
            .font(.caption.weight(.medium))
            .lineLimit(1)
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.downloadState {
        case .notDownloaded:
            Button(action: viewModel.startDownload) {
                capsule { Label("Download", systemImage: "arrow.down.circle") }
            }
            .disabled(viewModel.audioURL == nil)

        case .downloading:
            Button(action: viewModel.cancelDownload) {
                capsule {
                    HStack(spacing: 6) {
                        // Polls the progress itself: `downloadState` changes
                        // only when a download starts or ends.
                        LiveDownloadProgressRing(
                            episodeTitle: viewModel.episode.title,
                            podcastTitle: viewModel.podcastTitle,
                            color: .primary,
                            symbol: "xmark"
                        )
                        Text("Downloading")
                    }
                }
            }
            .accessibilityLabel("Cancel Download")

        case .finishing:
            capsule {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Saving")
                }
            }
            .accessibilityElement(children: .combine)

        case .downloaded:
            Menu {
                Button("Delete Download", systemImage: "trash", role: .destructive) {
                    showDeleteConfirmation = true
                }
            } label: {
                capsule { Label("Downloaded", systemImage: "checkmark.circle.fill") }
            }
            // macOS otherwise draws its own pop-up button instead of the label.
            .menuStyle(.button)
            .menuIndicator(.hidden)

        case .failed:
            Button(action: viewModel.startDownload) {
                capsule { Label("Retry Download", systemImage: "arrow.clockwise") }
            }
        }
    }

    private func capsule(@ViewBuilder _ label: () -> some View) -> some View {
        label()
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(.quaternary, in: .capsule)
            .contentShape(.capsule)
    }
}
