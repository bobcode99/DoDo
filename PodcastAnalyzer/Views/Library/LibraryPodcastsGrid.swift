//
//  LibraryPodcastsGrid.swift
//  PodcastAnalyzer
//
//  2-column podcast grid for the Library tab.
//  Extracted from LibraryView so SwiftUI can diff it independently.
//

import SwiftData
import SwiftUI

struct LibraryPodcastsGrid: View {
  let sortedPodcasts: [PodcastGridItem]
  let podcastModelByID: [PodcastInfoModel.ID: PodcastInfoModel]
  let modelContext: ModelContext
  let onError: (String) -> Void
  let onUnsubscribed: () -> Void

  @Environment(\.libraryGridColumns) private var gridColumns
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.zoomNamespace) private var zoomNamespace

  private var columns: [GridItem] {
    gridColumns.gridItems(isRegularWidth: horizontalSizeClass == .regular)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Your Podcasts")
          .font(.headline)
        Spacer()
        Text("\(sortedPodcasts.count)")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }

      if sortedPodcasts.isEmpty {
        emptyView
      } else {
        LazyVGrid(columns: columns, spacing: 16) {
          ForEach(sortedPodcasts) { item in
            if let model = podcastModelByID[item.id] {
              let route = PodcastBrowseRoute(podcastModel: model, zoomsFromSource: true)
              NavigationLink(value: route) {
                PodcastGridCell(item: item)
              }
              .buttonStyle(.plain)
              .contentShape(.rect)
              // The tile the episode list grows out of. Same id the destination
              // matches on — `PodcastBrowseRoute.id`.
              .zoomSource(id: route.id, in: zoomNamespace)
              .podcastContextMenu(
                podcast: model,
                modelContext: modelContext,
                onError: onError,
                onUnsubscribed: onUnsubscribed
              )
            }
          }
        }
        // Animates only the reposition when `sortedPodcasts` changes (e.g. a
        // background sync brings new episodes and a show jumps to the front).
        // The expensive rebuild already happened in applyPodcastsIfChanged, so
        // this animates cheap layout moves of stable-id cells, not the work.
        .animation(.smooth, value: sortedPodcasts)
      }
    }
  }

  private var emptyView: some View {
    ContentUnavailableView(
      "No Subscriptions",
      systemImage: "square.stack.3d.up",
      description: Text("Search and subscribe to podcasts to build your library")
    )
    .padding(.vertical, 40)
  }
}
