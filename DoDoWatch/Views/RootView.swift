//
//  RootView.swift
//  DoDoWatch
//
//  Home, Library, Search: the shape of the system Podcasts app on watch, with
//  the now-playing button in the corner of every screen. The player and the
//  episode "…" sheet are presented from here so any list can ask for them.
//

import SwiftData
import SwiftUI

struct RootView: View {
  @Environment(\.modelContext) private var modelContext
  @State private var router = WatchRouter.shared
  @State private var player = WatchAudioPlayer.shared
  @State private var session = WatchSessionManager.shared
  /// Opened once per launch at most; closing it must stay closed.
  @State private var didOpenPlayer = false

  private var somethingIsPlaying: Bool {
    player.isPlaying || session.nowPlaying?.isPlaying == true
  }

  var body: some View {
    NavigationStack(path: $router.path) {
      List {
        NavigationLink(value: WatchRoute.home) {
          MenuLabel("Home", systemImage: "house.fill")
        }
        NavigationLink(value: WatchRoute.library) {
          MenuLabel("Library", systemImage: "square.stack.fill")
        }
        NavigationLink(value: WatchRoute.search) {
          MenuLabel("Search", systemImage: "magnifyingglass")
        }
      }
      .navigationTitle("DoDo")
      .toolbarTitleDisplayMode(.large)
      .nowPlayingToolbar()
      .navigationDestination(for: WatchRoute.self) { route in
        switch route {
        case .home: HomeView()
        case .library: LibraryView()
        case .search: SearchView()
        case .saved: SavedView()
        case .downloads: DownloadsView()
        case .show(let show): ShowView(show: show)
        }
      }
      .sheet(item: $router.actionsEpisode) { episode in
        EpisodeActionsSheet(episode: episode)
      }
    }
    .sheet(isPresented: $router.isPlayerPresented) {
      PlayerScreen()
    }
    // Raising the wrist mid-episode should land on the controls, not the list.
    // The phone's state arrives a moment after launch, hence onChange too.
    .onAppear(perform: openPlayerIfPlaying)
    .onChange(of: somethingIsPlaying) { openPlayerIfPlaying() }
    #if DEBUG
    .task { DebugSeed.apply(to: modelContext) }
    #endif
  }

  private func openPlayerIfPlaying() {
    guard somethingIsPlaying, !didOpenPlayer else { return }
    didOpenPlayer = true
    router.isPlayerPresented = true
  }
}
