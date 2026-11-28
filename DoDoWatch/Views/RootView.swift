import SwiftData
import SwiftUI

struct RootView: View {
  @Environment(\.modelContext) private var modelContext
  @State private var router = WatchRouter.shared
  @State private var player = WatchAudioPlayer.shared
  @State private var session = WatchSessionManager.shared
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
