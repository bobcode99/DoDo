//
//  PopularShowsSection.swift
//  PodcastAnalyzer
//
//  The first few of the region's top podcasts.
//

import SwiftUI

struct PopularShowsSection: View {
  let viewModel: HomeViewModel

  @State private var subscribeError: String?
  @State private var columnCount = 1
  @ScaledMetric(relativeTo: .largeTitle) private var emptyGlyphSize: CGFloat = 40

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HomeSectionHeader(
        title: Text("Popular Shows"),
        subtitle: savedCaption,
        isLoading: viewModel.isLoadingTopPodcasts,
        route: viewModel.topPodcasts.isEmpty ? nil : PopularShowsDestination()
      )

      if viewModel.topPodcasts.isEmpty && !viewModel.isLoadingTopPodcasts {
        emptyState
      } else {
        list
      }
    }
    // No `.animation` on refresh: rows re-ranked by fresh data would slide, and
    // a sliding row hit-tests at its final spot, so a tap mid-slide opens the
    // show below the finger. Swap in place instead.
    .alert("Subscription Failed", item: $subscribeError) { _ in
      Button("OK", role: .cancel) {}
    } message: { message in
      Text(message)
    }
  }

  private func subscribe(to podcast: AppleRSSPodcast) {
    Task {
      do {
        try await viewModel.subscribe(to: podcast)
      } catch {
        subscribeError = error.localizedDescription
      }
    }
  }

  /// How old the shown chart is, once it can't be refreshed.
  private var savedCaption: Text? {
    guard viewModel.isOffline, let fetchedAt = viewModel.popularShowsFetchedAt else { return nil }
    return Text("Offline · saved \(fetchedAt, format: .relative(presentation: .named))")
  }

  private var emptyState: some View {
    VStack(spacing: 8) {
      Image(systemName: viewModel.isOffline ? "wifi.slash" : "chart.line.uptrend.xyaxis")
        .font(.system(size: emptyGlyphSize))
        .foregroundStyle(.gray)
      Text(viewModel.isOffline ? "You're offline" : "Unable to load popular shows")
        .font(.subheadline)
        .foregroundStyle(.secondary)
      if viewModel.isOffline {
        Text("Popular shows will appear once you're back online.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 32)
  }

  private var list: some View {
    LazyVGrid(columns: TopPodcastRow.columns, spacing: 0) {
      ForEach(viewModel.topPodcasts.prefix(5 * columnCount).enumerated(), id: \.element.id) { index, podcast in
        TopPodcastRow(
          podcast: podcast,
          rank: index + 1,
          isSubscribed: viewModel.isAlreadySubscribed(podcast),
          onSubscribe: { subscribe(to: podcast) }
        )
      }
    }
    .onGeometryChange(for: Int.self) { proxy in
      TopPodcastRow.columnCount(width: proxy.size.width)
    } action: { count in
      columnCount = count
    }
    .padding(.horizontal, HomeLayout.inset)
  }
}
