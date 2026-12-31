import SwiftUI

/// Play and Download on the episode page. On iPhone and iPad Play is the main
/// action and takes the width; on the Mac both are capsules.
struct EpisodePlaybackRow: View {
    let viewModel: EpisodeDetailViewModel
    /// Raises the page's own "Delete Download" question.
    @Binding var showDeleteConfirmation: Bool

    var body: some View {
        HStack(spacing: 10) {
            LivePlaybackButton(
                episodeTitle: viewModel.title,
                podcastTitle: viewModel.podcastTitle,
                duration: viewModel.knownDuration,
                lastPlaybackPosition: viewModel.lastPlaybackPosition,
                playbackProgress: viewModel.playbackProgress,
                isCompleted: viewModel.isCompleted,
                onPlay: { viewModel.playAction() },
                style: playStyle,
                isDisabled: viewModel.isPlayDisabled
            )

            EpisodeDownloadButton(viewModel: viewModel, showDeleteConfirmation: $showDeleteConfirmation)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var playStyle: LivePlaybackButton.ButtonStyle {
        #if os(iOS)
        .prominent
        #else
        .iconOnly
        #endif
    }
}

private struct EpisodeDownloadButton: View {
    let viewModel: EpisodeDetailViewModel
    @Binding var showDeleteConfirmation: Bool

    var body: some View {
        content
            .buttonStyle(.plain)
            #if os(iOS)
            .labelStyle(.iconOnly)
            .font(.title3)
            #else
            .labelStyle(.titleAndIcon)
            // Sized like the play button next to it.
            .font(.caption.weight(.medium))
            .lineLimit(1)
            #endif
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
                        #if os(macOS)
                        Text("Downloading")
                        #endif
                    }
                }
            }
            .accessibilityLabel("Cancel Download")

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
            #if os(iOS)
            .frame(width: 50, height: 50)
            .background(.quaternary, in: .circle)
            .contentShape(.circle)
            #else
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(.quaternary, in: .capsule)
            .contentShape(.capsule)
            #endif
    }
}
