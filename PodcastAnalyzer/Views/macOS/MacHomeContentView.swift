//
//  MacHomeContentView.swift
//  PodcastAnalyzer
//
//  macOS Home tab content — Up Next, For You, Trending Episodes, Popular Shows
//

#if os(macOS)
import SwiftData
import SwiftUI

struct MacHomeContentView: View {
  @State private var viewModel = HomeViewModel()
  @State private var syncManager = BackgroundSyncManager.shared
  @Environment(\.modelContext) private var modelContext
  @State private var showRegionPicker = false
  @AppStorage(HiddenCategories.key) private var hiddenCategoriesRaw = ""
  @AppStorage(UpNextCardCount.storageKey) private var upNextCardCount = 10

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 28) {
        upNextSection

        trendingEpisodesSection

        TopCategoriesSection(viewModel: viewModel, inset: 24)

        categorySection

        popularShowsSection
      }
      .padding(.vertical, 24)
    }
    .navigationTitle("Home")
    .navigationDestination(for: TrendingEpisodesDestination.self) { _ in
      TrendingEpisodesListView(episodes: viewModel.trendingEpisodes)
    }
    .navigationDestination(for: PopularShowsDestination.self) { _ in
      PopularShowsListView(viewModel: viewModel)
    }
    .navigationDestination(for: CategoryChartRoute.self) { route in
      CategoryChartView(genre: route.genre, viewModel: viewModel)
    }
    .navigationDestination(for: UpNextListRoute.self) { _ in
      // Bind to the live VM array (not the route's frozen snapshot) so
      // dismiss / play / completion updates immediately reflect on this page.
      UpNextListView(
        episodes: viewModel.upNextEpisodes,
        onToggleStar: { viewModel.toggleStar(for: $0) },
        onTogglePlayed: { viewModel.togglePlayed(for: $0) },
        onDownload: {
          DownloadManager.shared.downloadEpisode(
            episode: $0.episodeInfo,
            podcastTitle: $0.podcastTitle,
            language: $0.language
          )
        },
        onDeleteDownload: {
          DownloadManager.shared.deleteDownload(
            episodeTitle: $0.episodeInfo.title,
            podcastTitle: $0.podcastTitle
          )
        },
        onDismiss: { viewModel.dismissFromUpNext($0) }
      )
    }
    .toolbar {
      if syncManager.isSyncing {
        ToolbarItem(placement: .navigation) {
          HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            if syncManager.syncProgressTotal > 0 {
              Text("\(syncManager.syncProgressCurrent)/\(syncManager.syncProgressTotal)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
        }
      }
      ToolbarItem(placement: .primaryAction) {
        Button(action: { showRegionPicker = true }) {
          HStack(spacing: 4) {
            Text(viewModel.selectedRegionFlag)
              .font(.title3)
            Image(systemName: "chevron.down")
              .font(.caption2)
          }
        }
        .accessibilityLabel("Change region")
        .help("Change region")
      }
    }
    .sheet(isPresented: $showRegionPicker) {
      RegionPickerSheet(
        selectedRegion: $viewModel.selectedRegion,
        isPresented: $showRegionPicker
      )
      .frame(minWidth: 360, minHeight: 480)
    }
    .onAppear {
      viewModel.setModelContext(modelContext)
    }
    .onDisappear {
      viewModel.cleanup()
    }
  }

  // MARK: - Up Next Section

  @ViewBuilder
  private var upNextSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .bottom) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Up Next")
            .font(.title2)
            .bold()
          if viewModel.continueListeningCount > 0 {
            Text("\(viewModel.continueListeningCount) in progress")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        Spacer()

        if !viewModel.upNextEpisodes.isEmpty {
          NavigationLink(value: UpNextListRoute(episodes: viewModel.upNextEpisodes)) {
            Text("See All")
              .font(.subheadline)
              .foregroundStyle(.blue)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 24)

      if viewModel.upNextEpisodes.isEmpty {
        emptyState(
          systemImage: "play.circle",
          title: "No unplayed episodes",
          message: "Subscribe to podcasts to see new episodes here"
        )
      } else {
        ScrollView(.horizontal) {
          HStack(spacing: 14) {
            ForEach(viewModel.scoredUpNextEpisodes.prefix(upNextCardCount)) { scored in
              NavigationLink(
                value: EpisodeDetailRoute(
                  episode: scored.episode.episodeInfo,
                  podcastTitle: scored.episode.podcastTitle,
                  fallbackImageURL: scored.episode.imageURL,
                  podcastLanguage: scored.episode.language
                )
              ) {
                UpNextCard(
                  episode: scored.episode,
                  onPlay: { viewModel.playEpisode(scored.episode) },
                  reason: scored.reason
                )
              }
              .buttonStyle(.plain)
              .contextMenu {
                upNextContextMenu(for: scored.episode)
              }
            }
          }
          .padding(.horizontal, 24)
        }
        .scrollIndicators(.never)
        .animation(.default, value: viewModel.scoredUpNextIDs)
      }
    }
  }

  // MARK: - Trending Episodes Section

  @ViewBuilder
  private var trendingEpisodesSection: some View {
    if viewModel.showTrendingEpisodes
      && (!viewModel.trendingEpisodes.isEmpty || viewModel.isLoadingTrendingEpisodes) {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Top Episodes")
            .font(.title2)
            .bold()

          Spacer()

          if viewModel.isLoadingTrendingEpisodes {
            ProgressView().controlSize(.small)
          }

          if !viewModel.trendingEpisodes.isEmpty {
            NavigationLink(value: TrendingEpisodesDestination()) {
              HStack(spacing: 2) {
                Text("See All")
                  .font(.subheadline)
                Image(systemName: "chevron.right")
                  .font(.caption)
              }
              .foregroundStyle(.blue)
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, 24)

        if viewModel.trendingEpisodes.isEmpty && viewModel.isLoadingTrendingEpisodes {
          HStack {
            Spacer()
            ProgressView()
            Spacer()
          }
          .frame(height: 120)
        } else {
          MacTrendingEpisodesGrid(
            episodes: Array(viewModel.trendingEpisodes.prefix(12))
          )
        }
      }
    }
  }

  // MARK: - Category Section

  /// A wrapping grid rather than iPhone's sideways chip row: a mouse can't
  /// scroll sideways, and a window has the width to show every category.
  @ViewBuilder
  private var categorySection: some View {
    let genres = HiddenCategories.visible(hiddenCategoriesRaw)
    if !genres.isEmpty {
      categoryGrid(genres)
    }
  }

  private func categoryGrid(_ genres: [PodcastGenre]) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Browse by Category")
        .font(.title2)
        .bold()
        .padding(.horizontal, 24)

      LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
        ForEach(genres) { genre in
          MacCategoryTile(genre: genre)
        }
      }
      .padding(.horizontal, 24)
    }
  }

  // MARK: - Popular Shows Section

  @ViewBuilder
  private var popularShowsSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Popular Shows")
          .font(.title2)
          .bold()

        Spacer()

        if viewModel.isLoadingTopPodcasts {
          ProgressView().controlSize(.small)
        }

        if !viewModel.topPodcasts.isEmpty {
          NavigationLink(value: PopularShowsDestination()) {
            Text("See All")
              .font(.subheadline)
              .foregroundStyle(.blue)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 24)

      if viewModel.topPodcasts.isEmpty && !viewModel.isLoadingTopPodcasts {
        emptyState(
          systemImage: "chart.line.uptrend.xyaxis",
          title: "Unable to load popular shows",
          message: "Check your internet connection"
        )
      } else {
        // `TopPodcastRow` is designed for full-width list rows (trailing
        // chevron, single-line title, full-width Divider). Use a LazyVStack
        // so each row spans the section width — matches iOS HomeView.
        LazyVStack(spacing: 0) {
          ForEach(viewModel.topPodcasts.prefix(30).enumerated(), id: \.element.id) { index, podcast in
            TopPodcastRow(
              podcast: podcast,
              rank: index + 1,
              isSubscribed: viewModel.isAlreadySubscribed(podcast),
              onSubscribe: { viewModel.subscribeToPodcast(podcast) }
            )
          }
        }
        .padding(.horizontal, 24)
      }
    }
  }

  // MARK: - Helpers

  @ViewBuilder
  private func emptyState(
    systemImage: String,
    title: LocalizedStringKey,
    message: LocalizedStringKey
  ) -> some View {
    VStack(spacing: 8) {
      Image(systemName: systemImage)
        .font(.system(size: 40))
        .foregroundStyle(.gray)
      Text(title)
        .font(.subheadline)
        .foregroundStyle(.secondary)
      Text(message)
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 32)
  }

  private func upNextContextMenu(for episode: LibraryEpisode) -> UpNextContextMenu {
    let checker = EpisodeStatusChecker(episode: episode)
    let isQueued = AudioManager.shared.queue.contains { $0.id == episode.id }
    return UpNextContextMenu(
      episode: episode,
      isStarred: episode.isStarred,
      isCompleted: episode.isCompleted,
      downloadState: checker.downloadState,
      podcastModel: viewModel.findPodcastModel(for: episode.podcastTitle),
      onToggleStar: { viewModel.toggleStar(for: episode) },
      onTogglePlayed: { viewModel.togglePlayed(for: episode) },
      onPlayNext: {
        guard let playbackEpisode = PlaybackEpisode(episode) else { return }
        AudioManager.shared.playNext(playbackEpisode)
      },
      onAddToQueue: {
        guard let playbackEpisode = PlaybackEpisode(episode) else { return }
        AudioManager.shared.addToQueue(playbackEpisode)
      },
      onDownload: {
        DownloadManager.shared.downloadEpisode(
          episode: episode.episodeInfo,
          podcastTitle: episode.podcastTitle,
          language: episode.language
        )
      },
      onCancelDownload: {
        DownloadManager.shared.cancelDownload(
          episodeTitle: episode.episodeInfo.title,
          podcastTitle: episode.podcastTitle
        )
      },
      onDeleteDownload: {
        DownloadManager.shared.deleteDownload(
          episodeTitle: episode.episodeInfo.title,
          podcastTitle: episode.podcastTitle
        )
      },
      onRetryDownload: {
        DownloadManager.shared.downloadEpisode(
          episode: episode.episodeInfo,
          podcastTitle: episode.podcastTitle,
          language: episode.language
        )
      },
      onRemoveFromQueue: isQueued
        ? {
          guard let playbackEpisode = PlaybackEpisode(episode) else { return }
          AudioManager.shared.removeFromQueue(playbackEpisode)
        }
        : nil,
      onDismissSuggestion: { viewModel.dismissFromUpNext(episode) }
    )
  }
}

#endif

#if os(macOS)
private struct MacCategoryTile: View {
  let genre: PodcastGenre
  @State private var isHovered = false

  var body: some View {
    NavigationLink(value: CategoryChartRoute(genre: genre)) {
      HStack(spacing: 10) {
        Image(systemName: genre.symbol)
          .font(.title3)
          .foregroundStyle(genre.tint)
          .frame(width: 26)
        Text(genre.name)
          .font(.callout.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 14)
      .frame(height: 50)
      .background(genre.tint.opacity(isHovered ? 0.24 : 0.12), in: .rect(cornerRadius: 10))
      .contentShape(.rect(cornerRadius: 10))
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .animation(.easeOut(duration: 0.12), value: isHovered)
  }
}

#Preview("Category tiles") {
  NavigationStack {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
      ForEach(PodcastGenre.all) { MacCategoryTile(genre: $0) }
    }
    .padding(24)
    .frame(width: 900)
  }
}
#endif
