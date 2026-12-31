import SwiftUI

/// Expanded-player layout for every iPhone and iPad size: artwork and controls,
/// side by side when the player is wide enough for both, stacked otherwise.
struct ExpandedPlayerContent: View {
    let viewModel: ExpandedPlayerViewModel
    /// The words take the cover's place.
    let showsTranscript: Bool
    let onNavigateToEpisodeDetail: () -> Void
    let onOpenTranscript: () -> Void
    let onToggleTranscript: () -> Void
    let onNavigateToPodcast: () -> Void
    let onOpenQueue: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        GeometryReader { proxy in
            // Below this width, half the player is too narrow for the transport row.
            let isSideBySide = proxy.size.width >= 760 && proxy.size.width > proxy.size.height
            // `ArrangementView` hides its secondary view when asked to stack in a
            // space wider than it is tall, so that case takes the plain layout.
            if #available(iOS 27.1, macOS 27.1, *),
               isSideBySide || proxy.size.height >= proxy.size.width {
                // Keeps both halves clear of the fold on a foldable iPhone.
                ArrangementView {
                    stage(isSideBySide: isSideBySide)
                } secondary: {
                    controls(isSideBySide: isSideBySide)
                        .frame(maxHeight: isSideBySide ? .infinity : nil)
                        .splitArrangementFixedLayoutSize(horizontal: false, vertical: !isSideBySide)
                }
                .arrangementViewStyle(.split.axes(isSideBySide ? .horizontal : .vertical))
            } else {
                let layout = isSideBySide
                    ? AnyLayout(HStackLayout(spacing: 0))
                    : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    stage(isSideBySide: isSideBySide)
                    // Stacked, the controls take the height they need first.
                    controls(isSideBySide: isSideBySide)
                        .layoutPriority(isSideBySide ? 0 : 1)
                }
            }
        }
    }

    @ViewBuilder
    private func stage(isSideBySide: Bool) -> some View {
        if showsTranscript, let episode = viewModel.currentEpisode {
            VStack(spacing: 0) {
                if !isSideBySide {
                    info(isCompact: true).padding(.top, 20)
                }
                PlayerTranscriptView(episode: episode, info: viewModel.episodeInfo(for: episode))
                    // The show can load after the episode changed.
                    .id([episode.id, viewModel.podcastModel?.title])
            }
        } else {
            artwork
        }
    }

    private func info(isCompact: Bool) -> some View {
        PlayerEpisodeInfoView(
            viewModel: viewModel,
            isCompact: isCompact,
            onNavigateToEpisodeDetail: onNavigateToEpisodeDetail,
            onOpenTranscript: onOpenTranscript,
            onNavigateToPodcast: onNavigateToPodcast
        )
    }

    private var artwork: some View {
        // Takes the height the controls leave over, so a short display shrinks
        // the cover instead of cropping it.
        PlayerArtworkView(
            imageURL: viewModel.imageURL,
            song: viewModel.currentSong,
            isPlaying: viewModel.isPlaying,
            maxSize: horizontalSizeClass == .regular ? 360 : 280
        )
        // Room for the playing state, which scales the cover up by 8%.
        .padding(.horizontal, 24)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func controls(isSideBySide: Bool) -> some View {
        // The largest text sizes outgrow a short display; scroll only then, so a
        // drag anywhere else still dismisses the sheet.
        ViewThatFits(in: .vertical) {
            controlColumn(isSideBySide: isSideBySide)
            ScrollView { controlColumn(isSideBySide: isSideBySide) }
        }
        .frame(maxWidth: .infinity)
    }

    // The transport sits a little closer to the scrubber it controls than the
    // other rows do to each other.
    private func controlColumn(isSideBySide: Bool) -> some View {
        // Stacked, the title moves above the words and the volume makes room for them.
        let isTight = showsTranscript && !isSideBySide
        return VStack(spacing: isTight ? 16 : 24) {
            if !isTight { info(isCompact: false) }

            VStack(spacing: 20) {
                PlayerScrubberBar(viewModel: viewModel)
                PlayerControlsView(viewModel: viewModel)
            }

            if !isTight { PlayerVolumeRow() }

            PlayerBottomActionsView(
                queueCount: viewModel.queue.count,
                hasEpisode: viewModel.currentEpisode != nil,
                onNavigateToEpisodeDetail: onNavigateToEpisodeDetail,
                showsTranscript: showsTranscript,
                onToggleTranscript: onToggleTranscript,
                onOpenQueue: onOpenQueue
            )
        }
        .padding(.bottom, 12)
        .frame(maxWidth: 480)
    }
}
