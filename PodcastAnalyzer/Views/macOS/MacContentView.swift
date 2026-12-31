//
//  MacContentView.swift
//  PodcastAnalyzer
//
//  macOS-specific content view with sidebar navigation (like Apple Podcasts/Spotify)
//

#if os(macOS)
import SwiftData
import SwiftUI

// MARK: - Sidebar Navigation Item

enum MacSidebarItem: String, CaseIterable, Identifiable, Hashable {
  case home = "Home"
  case analysis = "Analysis"
  case search = "Search"
  // Library sub-items with unique identifiers
  case libraryPodcasts = "Library.Podcasts"
  case librarySaved = "Library.Saved"
  case libraryDownloaded = "Library.Downloaded"
  case libraryLatest = "Library.Latest"
  case libraryInProgress = "Library.InProgress"
  case libraryHistory = "Library.History"
  case libraryTranscribed = "Library.Transcribed"
  case libraryTranscribing = "Library.Transcribing"

  var id: String { rawValue }
}

// MARK: - Main Content View

struct MacContentView: View {
  // @Observable singletons: use computed properties for read-only access
  private var audioManager: AudioManager { .shared }
  private var notificationManager: NotificationNavigationManager { .shared }
  // importManager needs @State because $binding syntax is required for sheet
  @State private var importManager = PodcastImportManager.shared
  @Environment(\.modelContext) private var modelContext

  /// Saved with the window, so a relaunch reopens the section you left.
  @SceneStorage("sidebarSelection") private var sidebarSelection: MacSidebarItem = .home
  private var selectedSidebarItem: MacSidebarItem? { sidebarSelection }
  private var sidebarBinding: Binding<MacSidebarItem?> {
    Binding(get: { sidebarSelection }, set: { if let item = $0 { sidebarSelection = item } })
  }
  @State private var columnVisibility: NavigationSplitViewVisibility = .all
  @State private var showExpandedPlayer = false
  @State private var navigationPath = NavigationPath()
  /// Shared by the Library pages, so switching between them reloads nothing.
  @State private var library = LibraryViewModel()

  /// Where the full player asked to go; pushed once its sheet is gone.
  @State private var pageAfterPlayer: (any Hashable)?

  // Track if there's a current episode for mini player
  private var hasCurrentEpisode: Bool {
    audioManager.currentEpisode != nil
  }

  var body: some View {
    @Bindable var importManager = importManager

    NavigationSplitView(columnVisibility: $columnVisibility) {
      MacSidebar(selection: sidebarBinding)
        .navigationTitle("Podcasts")
        .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 300)
        .onChange(of: sidebarSelection) {
          // Reset the navigation path so any pushed view (e.g. EpisodeDetail) is
          // dismissed — this ensures onDisappear fires and ViewModels are cleaned up.
          navigationPath = NavigationPath()
        }
        .toolbar {
          ToolbarItem(placement: .primaryAction) {
            SettingsLink {
              Label("Settings", systemImage: "gearshape")
            }
            .labelStyle(.iconOnly)
            .help("Settings")
          }
        }
    } detail: {
      // Outside the stack, so the bar stays put across every push.
      mainContent
        .overlay(alignment: .bottom) {
          if hasCurrentEpisode {
            MacMiniPlayerBar(showExpandedPlayer: $showExpandedPlayer)
              .frame(maxWidth: 620)
              .padding(16)
              .transition(.move(edge: .bottom).combined(with: .opacity))
          }
        }
    }
    .navigationSplitViewStyle(.balanced)
    .animation(.easeInOut(duration: 0.25), value: hasCurrentEpisode)
    .frame(minWidth: 900, minHeight: 600)
    .sheet(isPresented: $showExpandedPlayer, onDismiss: pushPageAfterPlayer) {
      MacExpandedPlayerView { page in
        pageAfterPlayer = page
        showExpandedPlayer = false
      }
    }
    .sheet(isPresented: $importManager.showImportSheet) {
      PodcastImportSheet().frame(minWidth: 400, minHeight: 300)
    }
    .onChange(of: notificationManager.shouldNavigate, initial: true) { _, shouldNavigate in
      if shouldNavigate, let target = notificationManager.navigationTarget {
        handleNotificationNavigation(target: target)
      }
    }
    // Controls > Show Full Player, the widget's expand link, and the Open Now
    // Playing intent all raise this flag.
    .onChange(of: notificationManager.shouldExpandPlayer, initial: true) { _, shouldExpand in
      guard shouldExpand else { return }
      notificationManager.shouldExpandPlayer = false
      showExpandedPlayer = hasCurrentEpisode
    }
    .playbackAlerts()
  }

  // MARK: - Main Content

  @ViewBuilder
  private var mainContent: some View {
    NavigationStack(path: $navigationPath) {
      Group {
        switch selectedSidebarItem {
        case .home:
          MacHomeContentView()

        case .libraryPodcasts:
          MacLibraryPodcastsView(viewModel: library)
        case .librarySaved:
          LibrarySubpage(route: .saved, viewModel: library)
        case .libraryDownloaded:
          LibrarySubpage(route: .downloaded, viewModel: library)
        case .libraryLatest:
          LibrarySubpage(route: .latest, viewModel: library)
        case .libraryInProgress:
          LibrarySubpage(route: .collection(.inProgress), viewModel: library)
        case .libraryHistory:
          LibrarySubpage(route: .collection(.history), viewModel: library)
        case .libraryTranscribed:
          LibrarySubpage(route: .collection(.transcribed), viewModel: library)
        case .libraryTranscribing:
          TranscriptGenerationProgressOverallView(embedNavigationStack: false)

        case .search:
          MacSearchView { navigationPath.append($0) }

        case .analysis:
          AnalysisView()

        case .none:
          MacHomeContentView()
        }
      }
      .clearsMiniPlayer()
      .navigationDestination(for: EpisodeDetailRoute.self) { route in
        MacEpisodeDetailView(
          episode: route.episode,
          podcastTitle: route.podcastTitle,
          fallbackImageURL: route.fallbackImageURL,
          podcastLanguage: route.podcastLanguage ?? "en"
        )
        .clearsMiniPlayer()
      }
      .navigationDestination(for: EpisodeTranscriptRoute.self) { route in
        MacEpisodeTranscriptView(
          episode: route.episode,
          podcastTitle: route.podcastTitle,
          fallbackImageURL: route.fallbackImageURL,
          podcastLanguage: route.podcastLanguage ?? "en"
        )
        .clearsMiniPlayer()
      }
      .navigationDestination(for: EpisodeAIAnalysisRoute.self) { route in
        MacEpisodeAIAnalysisView(
          episode: route.episode,
          podcastTitle: route.podcastTitle,
          fallbackImageURL: route.fallbackImageURL,
          podcastLanguage: route.podcastLanguage ?? "en"
        )
        .clearsMiniPlayer()
      }
      .navigationDestination(for: PodcastBrowseRoute.self) { route in
        Group {
          if let model = route.podcastModel {
            EpisodeListView(podcastModel: model, initialFilter: route.initialFilter)
          } else {
            EpisodeListView(
              podcastName: route.podcastName,
              podcastArtwork: route.artworkURL,
              artistName: route.artistName,
              collectionId: route.collectionId ?? "",
              applePodcastUrl: route.applePodcastURL,
              initialFilter: route.initialFilter
            )
          }
        }
        .clearsMiniPlayer()
      }
      .navigationDestination(for: AppleRSSPodcast.self) { podcast in
        EpisodeListView(
          podcastName: podcast.name,
          podcastArtwork: podcast.safeArtworkUrl,
          artistName: podcast.artistName,
          collectionId: podcast.id,
          applePodcastUrl: podcast.url
        )
        .clearsMiniPlayer()
      }
      .navigationDestination(for: TrendingEpisodeDetailDestination.self) { dest in
        MacEpisodeDetailView(
          episode: dest.asPodcastEpisodeInfo,
          podcastTitle: dest.podcastName,
          fallbackImageURL: dest.podcastArtworkUrl
        )
        .clearsMiniPlayer()
      }
      .navigationDestination(for: LibrarySubpageRoute.self) { route in
        LibrarySubpage(route: route, viewModel: library)
          .clearsMiniPlayer()
      }
      // Lets rows inside the Transcribing destination push into the host stack.
      .navigationDestination(for: TranscriptJobRoute.self) { route in
        TranscriptJobEpisodeBridgeView(route: route)
          .clearsMiniPlayer()
      }
    }
  }

  // MARK: - Notification Navigation

  private func handleNotificationNavigation(target: NotificationNavigationTarget) {
    navigationPath.append(notificationManager.episodeRoute(for: target))
    notificationManager.clearNavigation()
  }

  private func pushPageAfterPlayer() {
    guard let page = pageAfterPlayer else { return }
    pageAfterPlayer = nil
    navigationPath.append(page)
  }
}

// MARK: - Sidebar

/// The sidebar list. Separate from `MacContentView` so it previews on its own,
/// without the detail column loading live data.
struct MacSidebar: View {
  @Binding var selection: MacSidebarItem?

  var body: some View {
    List(selection: $selection) {
      Section("Browse") {
        Label("Home", systemImage: "house")
          .tag(MacSidebarItem.home)

        Label {
          Text("Analysis")
        } icon: {
          Image(systemName: "sparkles")
            .foregroundStyle(.purple)
        }
        .tag(MacSidebarItem.analysis)
      }

      Section("Library") {
        Label {
          Text("Your Podcasts")
        } icon: {
          Image(systemName: "square.stack")
            .foregroundStyle(.blue)
        }
        .tag(MacSidebarItem.libraryPodcasts)

        Label {
          Text("Latest Episodes")
        } icon: {
          Image(systemName: "clock.fill")
            .foregroundStyle(.blue)
        }
        .tag(MacSidebarItem.libraryLatest)

        collectionLabel(.inProgress).tag(MacSidebarItem.libraryInProgress)

        Label {
          Text("Saved")
        } icon: {
          Image(systemName: "star.fill")
            .foregroundStyle(.yellow)
        }
        .tag(MacSidebarItem.librarySaved)

        Label {
          Text("Downloaded")
        } icon: {
          Image(systemName: "arrow.down.circle.fill")
            .foregroundStyle(.green)
        }
        .tag(MacSidebarItem.libraryDownloaded)

        collectionLabel(.history).tag(MacSidebarItem.libraryHistory)
        collectionLabel(.transcribed).tag(MacSidebarItem.libraryTranscribed)

        // Shows live counts from TranscriptManager.shared.activeJobs.
        // Isolated subview so progress ticks don't invalidate the whole sidebar.
        TranscribingSidebarLabel()
          .tag(MacSidebarItem.libraryTranscribing)
      }

      Section("Discover") {
        Label("Search", systemImage: "magnifyingglass")
          .tag(MacSidebarItem.search)
      }
    }
    // Selection highlight comes from the app accent (AccentColor asset), not
    // `.tint` — the asset carries a Mac-only grey for dark mode so the
    // selected row isn't a white bar behind white text.
    .listStyle(.sidebar)
  }

  private func collectionLabel(_ collection: LibraryEpisodeCollection) -> some View {
    Label {
      Text(collection.title)
    } icon: {
      Image(systemName: collection.symbol)
        .foregroundStyle(collection.tint)
    }
  }
}

// Sidebar label for the Transcribing destination. Observes TranscriptManager
// in isolation so progress ticks don't invalidate the entire sidebar List.
// The row is always present (so it's consistently selectable); the system
// badge hides itself at 0.
private struct TranscribingSidebarLabel: View {
  @State private var manager = TranscriptManager.shared

  var body: some View {
    let count = manager.activeJobCount
    Label {
      Text("Transcribing")
    } icon: {
      Image(systemName: "waveform.badge.plus")
        .foregroundStyle(count > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
        .symbolEffect(.variableColor.iterative, options: .repeat(.continuous), isActive: count > 0)
    }
    .badge(count)
  }
}

#Preview("Sidebar") {
  @Previewable @State var selection: MacSidebarItem? = .home
  NavigationSplitView {
    MacSidebar(selection: $selection)
      .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 300)
      .navigationTitle("Podcasts")
  } detail: {
    Text(selection?.rawValue ?? "")
  }
  .frame(width: 720, height: 480)
}

#Preview("Sidebar – Dark") {
  @Previewable @State var selection: MacSidebarItem? = .home
  NavigationSplitView {
    MacSidebar(selection: $selection)
      .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 300)
      .navigationTitle("Podcasts")
  } detail: {
    Text(selection?.rawValue ?? "")
  }
  .frame(width: 720, height: 480)
  .preferredColorScheme(.dark)
}

#endif
