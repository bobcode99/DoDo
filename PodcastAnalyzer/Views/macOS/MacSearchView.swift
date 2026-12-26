//
//  MacSearchView.swift
//  PodcastAnalyzer
//
//  macOS Search view — Apple Podcasts and library search
//

#if os(macOS)
import OSLog
import SwiftData
import SwiftUI

private let logger = Logger(subsystem: "com.podcast.analyzer", category: "MacSearchView")

struct MacSearchView: View {
  /// Pushes onto the window's stack, which owns the path.
  let onOpen: (any Hashable) -> Void

  @State private var viewModel = PodcastSearchViewModel()
  @Environment(\.modelContext) private var modelContext
  @Query(filter: #Predicate<PodcastInfoModel> { $0.isSubscribed == true })
  private var subscribedPodcasts: [PodcastInfoModel]

  @State private var selectedTab: SearchTab = .applePodcasts
  @State private var searchText = ""
  @State private var libraryPodcasts: [PodcastInfoModel] = []
  @State private var libraryEpisodes: [LibrarySearchEpisode] = []
  @State private var transcriptSearchVM = TranscriptSearchViewModel()
  /// What the library and transcript results are for.
  @State private var searched: TranscriptSearchKey?
  @State private var subscribeError: String?

  private var searchKey: TranscriptSearchKey {
    TranscriptSearchKey(tab: selectedTab, query: searchText)
  }

  var body: some View {
    VStack(spacing: 0) {
      // Tab selector
      tabSelector
        .padding(.horizontal, 16)
        .padding(.top, 8)

      switch selectedTab {
      case .transcripts:
        TranscriptSearchResultsView(
          viewModel: transcriptSearchVM,
          podcastTitles: subscribedPodcasts.map(\.title).sorted(),
          isQueryEmpty: searchText.isEmpty,
          isPending: searched != searchKey
        )
      case _ where searchText.isEmpty:
        emptySearchView
      case .applePodcasts:
        AppleSearchResultsView(
          isLoading: viewModel.isLoading
            || (viewModel.searchedText != searchText && viewModel.podcasts.isEmpty && viewModel.episodes.isEmpty),
          errorMessage: viewModel.errorMessage,
          podcasts: viewModel.podcasts,
          episodes: viewModel.episodes,
          isSubscribed: isSubscribed,
          onSubscribe: subscribeToPodcast,
          onNavigate: onOpen
        )
      case .library:
        if searched != searchKey && libraryPodcasts.isEmpty && libraryEpisodes.isEmpty {
          ProgressView()
            .frame(maxHeight: .infinity)
        } else {
          LibrarySearchResultsView(
            podcasts: libraryPodcasts,
            episodes: libraryEpisodes,
            onNavigate: onOpen,
            onPlay: { item in
              guard let episode = item.playbackEpisode else { return }
              // The row's button shows Pause while this episode plays.
              AudioManager.shared.play(episode: episode, audioURL: episode.audioURL, imageURL: episode.imageURL)
            }
          )
        }
      }
    }
    .navigationTitle("Search")
    .searchable(text: $searchText, prompt: "Podcasts & Episodes")
    .onSubmit(of: .search) {
      if selectedTab == .applePodcasts {
        viewModel.searchText = searchText
        viewModel.performSearch()
      }
    }
    .task(id: searchKey) {
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      await runSearch()
    }
    .alert("Subscription Failed", item: $subscribeError) { _ in
      Button("OK", role: .cancel) {}
    } message: { error in
      Text(error)
    }
  }

  // MARK: - Tab Selector

  private var tabSelector: some View {
    Picker("Search In", selection: $selectedTab) {
      ForEach(SearchTab.allCases, id: \.self) { tab in
        Text(tab.title).tag(tab)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
  }

  // MARK: - Empty Search View

  private var emptySearchView: some View {
    ContentUnavailableView(
      "Search for podcasts",
      systemImage: "magnifyingglass",
      description: Text(selectedTab == .applePodcasts
        ? "Find new podcasts to subscribe"
        : "Search your subscribed podcasts and episodes")
    )
  }

  // MARK: - Helper Methods

  /// Library matching reads each show's episode blob, which SwiftData decodes
  /// on every access, so it runs here once per settled query instead of in body.
  private func runSearch() async {
    guard !searchText.isEmpty else { return }
    switch selectedTab {
    case .applePodcasts:
      viewModel.searchText = searchText
      viewModel.performSearch()
    case .library:
      libraryPodcasts = subscribedPodcasts.filter { $0.title.localizedStandardContains(searchText) }
      libraryEpisodes = LibrarySearchFilter.episodes(
        in: subscribedPodcasts.map { $0.podcastInfo(with: $0.episodes(matching: searchText)) },
        matching: searchText
      )
    case .transcripts:
      await transcriptSearchVM.performSearch(query: searchText, podcasts: subscribedPodcasts)
    }
    if !Task.isCancelled { searched = searchKey }
  }

  private func isSubscribed(_ podcast: Podcast) -> Bool {
    subscribedPodcasts.contains { $0.title == podcast.collectionName }
  }

  private func subscribeToPodcast(_ podcast: Podcast) async {
    guard let feedUrl = podcast.feedUrl else { return }

    do {
      try modelContext.subscribe(await PodcastRssService().fetchPodcast(from: feedUrl))
    } catch {
      logger.error("Failed to subscribe: \(error.localizedDescription, privacy: .public)")
      subscribeError = error.localizedDescription
    }
  }
}

#endif
