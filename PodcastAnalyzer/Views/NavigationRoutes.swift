//
//  NavigationRoutes.swift
//  PodcastAnalyzer
//
//  Shared value-based navigation route types used across iOS and macOS.
//  Value-based NavigationLink(value:) + navigationDestination(for:) prevents
//  the legacy NavigationLink(destination:) from eagerly constructing destination
//  views before the user taps — eliminating the primary source of memory growth
//  when browsing large podcast episode lists.
//

// MARK: - Episode Detail Route

/// Navigation route that defers EpisodeDetailView construction until the user
/// actually taps the row. Carrying only value types keeps it cheap to create.
import SwiftUI
struct EpisodeDetailRoute: Hashable, Identifiable {
  let episode: PodcastEpisodeInfo
  let podcastTitle: String
  let fallbackImageURL: String?
  let podcastLanguage: String?
  /// Set only where the pushing view also carries `.zoomSource(id: route.id)`.
  ///
  /// A `.navigationTransition(.zoom)` with no matching source does not fall back
  /// to the plain push: it still swaps UIKit's edge-swipe pop for its own
  /// source-anchored dismiss, which then has nothing to shrink into, so the
  /// screen becomes unswipeable. Pushes from search, the mini player and
  /// notifications have no card to grow from and must leave this false.
  var zoomsFromSource: Bool = false

  var id: String {
    "\(podcastTitle)\u{1F}\(episode.id)"
  }

  // Written out rather than synthesized so `zoomsFromSource` stays out of
  // identity, as it does on the other two routes: it describes how the push
  // animates, not where it goes, and the same episode reached from Home and
  // from search must not compare as two different destinations.
  static func == (lhs: EpisodeDetailRoute, rhs: EpisodeDetailRoute) -> Bool {
    lhs.id == rhs.id
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }
}

// MARK: - macOS sub-page routes
//
// On macOS the episode detail is split into three NavigationStack pages
// (Summary / Transcript / AI Analysis). These routes push the Transcript and
// AI sub-pages from the Summary landing page.

struct EpisodeTranscriptRoute: Hashable, Identifiable {
  let episode: PodcastEpisodeInfo
  let podcastTitle: String
  let fallbackImageURL: String?
  let podcastLanguage: String?

  var id: String {
    "\(podcastTitle)\u{1F}\(episode.id)#transcript"
  }
}

struct EpisodeAIAnalysisRoute: Hashable, Identifiable {
  let episode: PodcastEpisodeInfo
  let podcastTitle: String
  let fallbackImageURL: String?
  let podcastLanguage: String?
  /// See `EpisodeDetailRoute.zoomsFromSource`.
  var zoomsFromSource: Bool = false

  var id: String {
    "\(podcastTitle)\u{1F}\(episode.id)#ai"
  }

  static func == (lhs: EpisodeAIAnalysisRoute, rhs: EpisodeAIAnalysisRoute) -> Bool {
    lhs.id == rhs.id
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }
}

// MARK: - Up Next List Route

/// Carries episodes to UpNextListView lazily — construction is deferred until navigation.
struct UpNextListRoute: Hashable {
  let episodes: [LibraryEpisode]

  static func == (lhs: UpNextListRoute, rhs: UpNextListRoute) -> Bool {
    lhs.episodes.map(\.id) == rhs.episodes.map(\.id)
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(episodes.map(\.id))
  }
}

// MARK: - Library Sub-page Routes

/// Identifies which library sub-page to navigate to.
enum LibrarySubpageRoute: Hashable {
  case saved
  case downloaded
  case downloadedPodcast(String)
  case latest
  case downloadingEpisodes
  case collection(LibraryEpisodeCollection)
}

/// Library episode lists built from stored episode rows.
enum LibraryEpisodeCollection: Hashable {
  case inProgress
  case history
  case transcribed
}

/// Value-based navigation route for EpisodeListView. Using a route type
/// prevents legacy NavigationLink(destination:) from constructing the
/// destination view eagerly before the user actually navigates to it.
struct PodcastBrowseRoute: Hashable, Identifiable {
  /// Non-nil when navigating to a subscribed podcast from the library.
  let podcastModel: PodcastInfoModel?
  /// Non-nil when navigating to an unsubscribed podcast from browse/search.
  let collectionId: String?
  /// See `EpisodeDetailRoute.zoomsFromSource`.
  var zoomsFromSource: Bool = false
  let podcastName: String
  let artistName: String
  let artworkURL: String
  let applePodcastURL: String?
  let initialFilter: EpisodeFilter

  /// Convenience init for a subscribed PodcastInfoModel.
  init(
    podcastModel: PodcastInfoModel,
    initialFilter: EpisodeFilter = .all,
    zoomsFromSource: Bool = false
  ) {
    self.podcastModel = podcastModel
    self.zoomsFromSource = zoomsFromSource
    self.collectionId = nil
    // Read the denormalized mirrors, never `podcastInfo.*`: this init runs for
    // every visible grid cell on each Library render (and again on back-nav),
    // and touching `podcastInfo` faults+decodes the entire episodes blob on the
    // main thread — the source of the library⇆episodeList navigation lag.
    self.podcastName = podcastModel.title
    self.artistName = ""
    self.artworkURL = podcastModel.imageURL
    self.applePodcastURL = nil
    self.initialFilter = initialFilter
  }

  /// Convenience init for an unsubscribed podcast from the Apple Podcasts directory.
  init(
    podcastName: String,
    artworkURL: String,
    artistName: String,
    collectionId: String,
    applePodcastURL: String?,
    initialFilter: EpisodeFilter = .all
  ) {
    self.podcastModel = nil
    self.collectionId = collectionId
    self.podcastName = podcastName
    self.artistName = artistName
    self.artworkURL = artworkURL
    self.applePodcastURL = applePodcastURL
    self.initialFilter = initialFilter
  }

  var id: String {
    if let model = podcastModel {
      return model.id.uuidString
    }
    return collectionId ?? podcastName
  }

  // Hashable conformance — PodcastInfoModel is a class so use ObjectIdentifier.
  static func == (lhs: PodcastBrowseRoute, rhs: PodcastBrowseRoute) -> Bool {
    if let lm = lhs.podcastModel, let rm = rhs.podcastModel {
      return ObjectIdentifier(lm) == ObjectIdentifier(rm) && lhs.initialFilter == rhs.initialFilter
    }
    return lhs.collectionId == rhs.collectionId
      && lhs.podcastName == rhs.podcastName
      && lhs.initialFilter == rhs.initialFilter
  }

  func hash(into hasher: inout Hasher) {
    if let model = podcastModel {
      hasher.combine(ObjectIdentifier(model))
      hasher.combine(initialFilter)
    } else {
      hasher.combine(collectionId)
      hasher.combine(podcastName)
      hasher.combine(initialFilter)
    }
  }
}
