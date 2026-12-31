//
//  MacHomeContentView.swift
//  PodcastAnalyzer
//
//  The Mac's Home: the iPhone's sections, with the categories as a grid.
//

#if os(macOS)
import SwiftData
import SwiftUI

struct MacHomeContentView: View {
  @State private var viewModel = HomeViewModel()
  @State private var syncManager = BackgroundSyncManager.shared
  @Environment(\.modelContext) private var modelContext
  @State private var showRegionPicker = false
  @State private var showNotificationInbox = false
  @AppStorage(HiddenCategories.key) private var hiddenCategoriesRaw = ""

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 28) {
        UpNextSection(viewModel: viewModel)

        TrendingEpisodesSection(viewModel: viewModel)

        TopCategoriesSection(viewModel: viewModel)

        categorySection

        PopularShowsSection(viewModel: viewModel)
      }
      .padding(.vertical, 24)
    }
    .navigationTitle("Home")
    .navigationDestination(for: TrendingEpisodesDestination.self) { _ in
      TrendingEpisodesListView(episodes: viewModel.trendingEpisodes)
        .clearsMiniPlayer()
    }
    .navigationDestination(for: PopularShowsDestination.self) { _ in
      PopularShowsListView(viewModel: viewModel)
        .clearsMiniPlayer()
    }
    .navigationDestination(for: CategoryChartRoute.self) { route in
      CategoryChartView(genre: route.genre, viewModel: viewModel)
        .clearsMiniPlayer()
    }
    .navigationDestination(for: UpNextListRoute.self) { _ in
      UpNextListView(viewModel: viewModel)
        .clearsMiniPlayer()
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
        NotificationBellButton(showInbox: $showNotificationInbox)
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
    .sheet(isPresented: $showNotificationInbox) {
      NotificationInboxView()
        .frame(minWidth: 420, minHeight: 480)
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
      HomeSectionHeader(title: Text("Browse by Category"), route: CategoryChartRoute())

      LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
        ForEach(genres) { genre in
          MacCategoryTile(genre: genre)
        }
      }
      .padding(.horizontal, HomeLayout.inset)
    }
  }
}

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
