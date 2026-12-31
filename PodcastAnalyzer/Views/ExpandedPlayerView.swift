#if os(iOS)
import SwiftData
import SwiftUI

struct ExpandedPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var viewModel = ExpandedPlayerViewModel()
    @State private var showQueue = false
    @State private var showsTranscript = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The Bool opens the episode's transcript page instead of its detail page.
    var onNavigateToEpisodeDetail: ((PodcastEpisodeInfo, String, String?, String?, Bool) -> Void)?
    var onNavigateToPodcast: ((PodcastInfoModel) -> Void)?

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [Color.gray.opacity(0.3), Color.platformBackground],
                    startPoint: .top,
                    endPoint: .center
                )
                .ignoresSafeArea()

                ExpandedPlayerContent(
                    viewModel: viewModel,
                    showsTranscript: showsTranscript && !viewModel.isSong,
                    onNavigateToEpisodeDetail: { navigateToEpisodeDetail(transcript: false) },
                    onOpenTranscript: { navigateToEpisodeDetail(transcript: true) },
                    onToggleTranscript: {
                        withAnimation(reduceMotion ? nil : .smooth) { showsTranscript.toggle() }
                    },
                    onNavigateToPodcast: navigateToPodcast,
                    onOpenQueue: { showQueue = true }
                )
            }
            .onAppear {
                viewModel.setModelContext(modelContext)
            }
            .onDisappear {
                viewModel.cleanup()
            }
            .onChange(of: viewModel.currentEpisode?.id) {
                viewModel.checkEpisodeChange()
            }
        }
        .sheet(isPresented: $showQueue) {
            QueueSheet(viewModel: viewModel)
                .playbackAlerts(isFrontmost: showQueue)
        }
        .playbackAlerts(isFrontmost: !showQueue)
    }

    private func navigateToEpisodeDetail(transcript: Bool) {
        guard let episode = viewModel.currentEpisode else { return }
        dismiss()
        onNavigateToEpisodeDetail?(
            viewModel.episodeInfo(for: episode), episode.podcastTitle, episode.imageURL,
            viewModel.podcastModel?.feedLanguage, transcript)
    }

    private func navigateToPodcast() {
        guard let podcastModel = viewModel.podcastModel else { return }
        dismiss()
        onNavigateToPodcast?(podcastModel)
    }
}

// Presented the same way the app does (sheet + player sizing) so the canvas
// shows real sizing on iPad/iPhone. Player chrome renders; episode text is
// empty here because the view model reads the live audio manager singleton.
#Preview {
    @Previewable @State var show = true
    Color.platformBackground
        .ignoresSafeArea()
        .sheet(isPresented: $show) {
            ExpandedPlayerView()
                .presentationSizing(.player)
        }
}
#endif
