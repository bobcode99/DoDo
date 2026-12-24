//
//  MacLibraryPodcastsView.swift
//  PodcastAnalyzer
//
//  macOS Library — Podcasts grid
//

#if os(macOS)
import SwiftData
import SwiftUI

struct MacLibraryPodcastsView: View {
  @State private var viewModel = LibraryViewModel(modelContext: nil)
  @Environment(\.modelContext) private var modelContext
  @State private var errorMessage: String?

  @Query(
    filter: #Predicate<PodcastInfoModel> { $0.isSubscribed },
    sort: \.lastUpdated,
    order: .reverse
  ) private var subscribedPodcasts: [PodcastInfoModel]

  private let columns = [
    GridItem(.adaptive(minimum: 150, maximum: 180), spacing: 16)
  ]

  var body: some View {
    ScrollView {
      LazyVGrid(columns: columns, spacing: 20) {
        ForEach(viewModel.podcastsSortedByLatestEpisode) { podcast in
          NavigationLink(value: PodcastBrowseRoute(podcastModel: podcast)) {
            MacPodcastGridCell(podcast: podcast)
          }
          .buttonStyle(.plain)
          .podcastContextMenu(podcast: podcast, modelContext: modelContext, onError: { errorMessage = $0 })
        }
      }
      .padding(24)
    }
    .overlay {
      if viewModel.podcastsSortedByLatestEpisode.isEmpty {
        ContentUnavailableView(
          "No Subscriptions",
          systemImage: "square.stack.3d.up",
          description: Text("Search and subscribe to podcasts to build your library")
        )
      }
    }
    .alert("Error", item: $errorMessage) { _ in
    } message: { message in
      Text(message)
    }
    .navigationTitle("Your Podcasts")
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button("Refresh", systemImage: "arrow.clockwise") {
          Task { await viewModel.refreshAllPodcasts() }
        }
        .help("Refresh")
        .disabled(viewModel.isLoading)
      }
    }
    .onAppear {
      viewModel.setModelContext(modelContext)
      viewModel.setPodcasts(subscribedPodcasts)
    }
    .onDisappear {
      viewModel.cleanup()
    }
    .onChange(of: subscribedPodcasts) { _, newPodcasts in
      viewModel.setPodcasts(newPodcasts)
    }
  }
}

// MARK: - Podcast Grid Cell

struct MacPodcastGridCell: View {
  let podcast: PodcastInfoModel

  /// Most recent episode pubDate, formatted as "2 days ago" etc.
  /// Mirrors the iOS PodcastGridCell so Mac users see the same
  /// "freshness" cue as on iPhone.
  private var latestEpisodeDateString: String? {
    // The denormalized mirror, not a live scan of `podcastInfo.episodes` —
    // that decoded the whole blob per cell on every render, to recompute a
    // value the model already stores.
    guard let date = podcast.latestEpisodeDate else { return nil }
    return Formatters.formatRelativeDate(date, locale: Formatters.appLocale)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      CachedArtworkImage(urlString: podcast.imageURL, size: 150, cornerRadius: 10)
        .overlay(alignment: .topTrailing) {
          if podcast.feedProblem != nil { FeedProblemBadge() }
        }

      Text(podcast.title)
        .font(.caption)
        .fontWeight(.medium)
        .lineLimit(2)

      if let dateStr = latestEpisodeDateString {
        Text(dateStr)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
    .frame(width: 150)
  }
}
#endif
