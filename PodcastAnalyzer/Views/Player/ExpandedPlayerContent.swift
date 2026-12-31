import SwiftUI

/// Expanded-player layout for every iPhone and iPad size: artwork and controls,
/// side by side when the player is wide enough for both, stacked otherwise.
struct ExpandedPlayerContent: View {
    let viewModel: ExpandedPlayerViewModel
    let onNavigateToEpisodeDetail: () -> Void
    let onOpenTranscript: () -> Void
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
                    artwork
                } secondary: {
                    controls
                        .frame(maxHeight: isSideBySide ? .infinity : nil)
                        .splitArrangementFixedLayoutSize(horizontal: false, vertical: !isSideBySide)
                }
                .arrangementViewStyle(.split.axes(isSideBySide ? .horizontal : .vertical))
            } else {
                let layout = isSideBySide
                    ? AnyLayout(HStackLayout(spacing: 0))
                    : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    artwork
                    // Stacked, the controls take the height they need first.
                    controls
                        .layoutPriority(isSideBySide ? 0 : 1)
                }
            }
        }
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
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controls: some View {
        // The largest text sizes outgrow a short display; scroll only then, so a
        // drag anywhere else still dismisses the sheet.
        ViewThatFits(in: .vertical) {
            controlColumn
            ScrollView { controlColumn }
        }
        .frame(maxWidth: .infinity)
    }

    // The transport sits a little closer to the scrubber it controls than the
    // other rows do to each other.
    private var controlColumn: some View {
        VStack(spacing: 24) {
            PlayerEpisodeInfoView(
                viewModel: viewModel,
                onNavigateToEpisodeDetail: onNavigateToEpisodeDetail,
                onNavigateToPodcast: onNavigateToPodcast
            )

            VStack(spacing: 20) {
                PlayerScrubberBar(viewModel: viewModel)
                PlayerControlsView(viewModel: viewModel)
            }

            PlayerVolumeRow()

            PlayerBottomActionsView(
                queueCount: viewModel.queue.count,
                hasEpisode: viewModel.currentEpisode != nil,
                onNavigateToEpisodeDetail: onNavigateToEpisodeDetail,
                onOpenTranscript: onOpenTranscript,
                onOpenQueue: onOpenQueue
            )
        }
        .padding(.bottom, 12)
        .frame(maxWidth: 480)
    }
}
