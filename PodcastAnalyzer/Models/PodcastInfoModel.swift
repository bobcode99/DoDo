import Foundation
import OSLog
import SwiftData

// MARK: - AutoDownloadPolicy

/// Which new episodes download by themselves, and how many of those stay.
/// A show can follow the global policy (`useDefault`) or set its own.
/// Auto-downloads that fall out of the window are removed; starred and
/// manually downloaded episodes never are.
nonisolated enum AutoDownloadPolicy: Hashable, Sendable {
  case useDefault
  case off
  case latest(Int)
  case days(Int)
  case allNew

  static let globalKey = "autoDownloadPolicy"

  /// Every policy a person can pick, in menu order. `useDefault` is offered
  /// only per show.
  static let choices: [AutoDownloadPolicy] = [
    .off, .latest(1), .latest(2), .latest(3), .latest(5), .latest(10),
    .days(1), .days(7), .days(14), .days(30), .allNew,
  ]

  static var global: AutoDownloadPolicy {
    let policy = AutoDownloadPolicy(rawValue: UserDefaults.standard.string(forKey: globalKey) ?? "")
    return policy == .useDefault ? .off : policy
  }

  init(rawValue: String) {
    let parts = rawValue.split(separator: ":")
    switch (parts.first, parts.count == 2 ? Int(parts[1]) : nil) {
    case ("off", _): self = .off
    case ("all", _): self = .allNew
    case ("latest", let count?): self = .latest(count)
    case ("days", let count?): self = .days(count)
    default: self = .useDefault
    }
  }

  var rawValue: String {
    switch self {
    case .useDefault: "default"
    case .off: "off"
    case .latest(let count): "latest:\(count)"
    case .days(let count): "days:\(count)"
    case .allNew: "all"
    }
  }

  @MainActor var displayName: String {
    switch self {
    case .useDefault:
      String(format: String.appLocalized("Default (%@)"), Self.global.displayName)
    case .off: String.appLocalized("Off")
    case .latest(1): String.appLocalized("Latest Episode")
    case .latest(let count): String(format: String.appLocalized("Latest %lld Episodes"), count)
    case .days(1): String.appLocalized("Last 24 Hours")
    case .days(let count): String(format: String.appLocalized("Last %lld Days"), count)
    case .allNew: String.appLocalized("All New Episodes")
    }
  }

  /// Whether an episode falls inside the window this policy downloads and
  /// keeps. `latestTitles` holds the show's newest episodes for `.latest`.
  func covers(title: String, pubDate: Date?, latestTitles: Set<String>, now: Date = .now) -> Bool {
    switch self {
    case .useDefault, .off: false
    case .latest: latestTitles.contains(title)
    case .days(let count): (pubDate ?? .distantPast) >= now.addingTimeInterval(-Double(count) * 86_400)
    case .allNew: true
    }
  }
}

// MARK: - AutoAddToQueueSetting

/// Where new episodes of a show go in the play queue when a sync finds them.
enum AutoAddToQueueSetting: String, CaseIterable {
  case off
  case top
  case bottom

  var displayName: String {
    switch self {
    case .off:    String.appLocalized("Off")
    case .top:    String.appLocalized("Add to Top")
    case .bottom: String.appLocalized("Add to Bottom")
    }
  }
}

// MARK: - Library Ordering

/// The order the Library grids present subscribed shows in: newest episode
/// first.
///
/// Not `lastUpdated` — that records when we last *synced*, so a refresh that
/// finds nothing new still restamps every feed and reshuffles the grid, while
/// a show that actually published stays put.
enum PodcastRecencyOrder {
  /// Undated feeds sink to the bottom; the title breaks ties, because
  /// `sorted(by:)` is not stable and the grid animates position changes.
  nonisolated static func isOrderedBefore(
    _ lhsDate: Date?, _ lhsTitle: String,
    _ rhsDate: Date?, _ rhsTitle: String
  ) -> Bool {
    let lhs = lhsDate ?? .distantPast
    let rhs = rhsDate ?? .distantPast
    if lhs != rhs { return lhs > rhs }
    return lhsTitle.localizedCaseInsensitiveCompare(rhsTitle) == .orderedAscending
  }
}

@Model
class PodcastInfoModel {
  // Indexes for the hot query paths: the subscribed-podcasts @Query, identity
  // lookups by rssUrl/title, and recency sorting.
  #Index<PodcastInfoModel>([\.isSubscribed], [\.rssUrl], [\.title], [\.lastUpdated])

  var id = UUID()

  /// Where episodes lived before `PodcastEpisodeModel`. Only
  /// `EpisodeRowMigration` reads it; delete the two together.
  @Attribute(originalName: "podcastInfo") var legacyPodcastInfo = PodcastInfo()

  /// False only on a show `EpisodeRowMigration` still has to move.
  var hasEpisodeRows: Bool = false

  /// Feed description (mirrors podcastInfo.podcastInfoDescription).
  var feedDescription: String?

  /// Feed credits (mirrors podcastInfo.peopleJSON).
  var feedPeopleJSON: String?

  var dateAdded = Date()
  var lastUpdated = Date()

  /// Whether the user has subscribed to this podcast.
  /// false = browsed/cached podcast, true = subscribed podcast
  ///
  /// didSet pushes to iCloud (SubscriptionSyncCoordinator) here rather than
  /// at each call site: subscribe/unsubscribe is toggled directly on this
  /// property from ~8 places (PodcastSubscriptionViewModel, HomeViewModel,
  /// SearchView, EpisodeListView, PodcastContextMenu). Centralizing means
  /// Mutate through `setSubscribed(_:)`, never directly: SwiftData quietly
  /// ignores property observers on managed @Model instances, so a `didSet`
  /// here never fires for fetched models and subscribe/unsubscribe changes
  /// silently skip iCloud. Call sites that construct an already-subscribed
  /// model (import, silent resubscribe) call
  /// `SubscriptionSyncCoordinator.sync(from:)` explicitly after insert.
  var isSubscribed: Bool = false

  /// The single funnel for subscribe/unsubscribe on an existing model —
  /// flips the flag and mirrors the change to the CloudKit store.
  @MainActor
  func setSubscribed(_ subscribed: Bool) {
    guard subscribed != isSubscribed else { return }
    isSubscribed = subscribed
    SubscriptionSyncCoordinator.shared.sync(from: self)
  }

  // MARK: - Queryable Properties (Swift 6 Predicate Compatibility)
  // These top-level properties enable #Predicate to work without nested keypaths
  // which don't conform to Sendable in Swift 6 strict concurrency mode

  /// Podcast title for predicate queries (mirrors podcastInfo.title)
  var title: String = ""

  /// RSS URL for predicate queries (mirrors podcastInfo.rssUrl)
  var rssUrl: String = ""

  // MARK: - Denormalized grid fields
  // Mirror the handful of podcast-level values the Library grid renders +
  // sorts on, so the grid never has to decode the full `podcastInfo` episode
  // blob just to draw artwork and a date. Kept in sync by `applyPodcastInfo`
  // / init; legacy rows are backfilled by `EpisodeRowMigration`.

  /// Podcast artwork URL (mirrors podcastInfo.imageURL).
  var imageURL: String = ""
  /// Number of episodes in the current snapshot (mirrors podcastInfo.episodes.count).
  var episodeCount: Int = 0
  /// Newest episode pubDate in the snapshot — drives the grid's recency sort.
  var latestEpisodeDate: Date?

  /// Stores either an ETag token or a Last-Modified date string from the last
  /// successful RSS fetch (AntennaPod dual-field trick). nil = never fetched.
  var httpCacheHeader: String?

  /// First and latest refresh failure since the feed last answered, both nil
  /// while it works. See `PodcastInfoModel+FeedHealth`.
  var feedFailingSince: Date?
  var feedLastFailure: Date?
  /// A `FeedProblem` raw value: why the latest refresh failed.
  var feedProblemRaw: String?

  /// Predicted date of the next new episode based on release cadence analysis.
  /// nil = not yet analysed or cadence is irregular.
  var predictedNextReleaseDate: Date?

  /// Human-readable cadence detected by ReleaseScheduleGuesser (e.g. "weekly").
  var detectedCadence: String?

  // MARK: - Per-Podcast Automation

  /// When `true`, new episodes from this podcast get a transcript
  /// automatically: the feed's own when it has one, else the engine picked in
  /// Settings: Yap from the feed URL, or a local engine once the episode is
  /// downloaded, gated by the device's charging state. Respects `TranscriptManager`'s per-podcast
  /// session failure cap.
  var autoTranscribeNewEpisodes: Bool = false

  /// This show's `AutoDownloadPolicy`, as its raw value. "default" follows
  /// the global policy.
  var autoDownloadPolicyRaw: String = AutoDownloadPolicy.useDefault.rawValue

  /// The policy in force: this show's own, or the global one.
  var autoDownloadPolicy: AutoDownloadPolicy {
    let own = AutoDownloadPolicy(rawValue: autoDownloadPolicyRaw)
    return own == .useDefault ? .global : own
  }

  /// New episodes download automatically under the policy in force.
  var downloadsNewEpisodes: Bool { autoDownloadPolicy != .off }

  /// The show's newest episode titles, enough for a `.latest` window.
  func latestTitles(for policy: AutoDownloadPolicy) -> Set<String> {
    guard case .latest(let count) = policy else { return [] }
    return Set(latestEpisodes(count).map(\.title))
  }

  var watchEpisodeCount: Int = 0

  /// Whether a sync sends a notification for this show's new episodes, when
  /// New Episode Notifications is on. Automation (download, queue) ignores it.
  var notifyNewEpisodes: Bool = true

  /// Lists this show's episodes oldest first, for serials heard in order.
  var episodesOldestFirst: Bool = false

  /// Playback speed for this show, overriding the global default.
  /// 0 = use the global default (a real speed is never 0, so no separate flag).
  var playbackSpeedOverride: Float = 0

  /// Seconds to skip at the start of every episode of this show — the fixed
  /// sponsor read or theme tune. 0 = play from the beginning.
  var skipIntroSeconds: Int = 0

  /// Seconds to treat as the end of every episode of this show, so the trailing
  /// credits/promo don't have to be sat through and the episode still marks
  /// played. 0 = play to the real end.
  var skipOutroSeconds: Int = 0

  /// Whether new episodes of this show are added to the play queue on sync, and
  /// at which end. Stored as a raw string, like `autoDownloadPolicyRaw`.
  var autoAddToQueueSetting: String = AutoAddToQueueSetting.off.rawValue

  /// Comma-separated include terms (case-insensitive). Empty = no filter.
  var episodeFilterInclude: String = ""
  /// Comma-separated exclude terms (case-insensitive). Empty = no filter.
  var episodeFilterExclude: String = ""
  /// Minimum episode duration in seconds; 0 = no minimum.
  var episodeFilterMinDuration: Int = 0

  /// `itunes:author` as published. Often a company rather than a person, so it
  /// is only used as a host when nothing better names one.
  var feedAuthor: String = ""

  /// Feed language code (mirrors podcastInfo.language). Denormalized for the
  /// same reason as the grid fields above: the show header renders the language
  /// on the navigation path, before anything has decoded the episode blob.
  var feedLanguage: String = ""

  /// Feed category (mirrors podcastInfo.category), so Home can rank listening
  /// by category without decoding episode blobs. nil until the feed is read
  /// with category support; sync refetches those rows in full once.
  var feedCategory: String?

  /// Hosts credited by `<podcast:person>` at channel level.
  /// Distinct from `hostNames`, which the user maintains and which wins.
  var feedHostNames: [String] = []

  /// Episode GUID → guest names, as JSON.
  ///
  /// A `[String: [String]]` stored property crashes when SwiftData materializes
  /// the model, so this follows the same JSON-column shape as
  /// `EpisodeTranscriptModel.segmentsJSON`.
  var episodeGuestsJSON: String = ""

  /// Decoded view of `episodeGuestsJSON`.
  var episodeGuestNames: [String: [String]] {
    get {
      guard let data = episodeGuestsJSON.data(using: .utf8),
            let decoded = try? JSONDecoder().decode([String: [String]].self, from: data)
      else { return [:] }
      return decoded
    }
    set {
      guard !newValue.isEmpty,
            let data = try? JSONEncoder().encode(newValue),
            let json = String(data: data, encoding: .utf8)
      else {
        episodeGuestsJSON = ""
        return
      }
      episodeGuestsJSON = json
    }
  }

  /// The show's regular hosts, in speaking prominence order.
  ///
  /// Feeds the AI analysis prompt so the model knows who is in the room, and is
  /// appended to the speech recognizer's contextual strings so the same names
  /// come out spelled correctly — one entry, both benefits. Kept apart from
  /// `transcriptionTerms` because those are jargon with no speaking role.
  var hostNames: [String] = []

  /// Per-podcast transcription vocabulary: proper nouns / jargon (host & guest
  /// names, companies, terms) applied to the SpeechAnalyzer as contextual
  /// strings so on-device transcription spells them correctly. User-edited and
  /// not derived from the RSS feed — it lives on the row, so it survives a feed
  /// rename (unlike a title-keyed store). Distinct from the AI "Show Format".
  var transcriptionTerms: [String] = []

  /// The show without its episodes: add one to the store with
  /// `ModelContext.insertPodcast`, which writes those too.
  init(podcastInfo: PodcastInfo, lastUpdated: Date, isSubscribed: Bool = true) {
    self.id = UUID()
    self.hasEpisodeRows = true
    self.dateAdded = Date()
    self.lastUpdated = lastUpdated
    self.isSubscribed = isSubscribed
    // Initialize queryable properties
    self.title = podcastInfo.title
    self.rssUrl = podcastInfo.rssUrl
    // Initialize denormalized grid mirrors
    self.imageURL = podcastInfo.imageURL
    self.episodeCount = podcastInfo.episodes.count
    self.latestEpisodeDate = podcastInfo.episodes.lazy.compactMap(\.pubDate).max()
    self.feedAuthor = podcastInfo.author ?? ""
    self.feedLanguage = podcastInfo.language
    self.feedCategory = podcastInfo.category
    self.feedDescription = podcastInfo.podcastInfoDescription
    self.feedPeopleJSON = podcastInfo.peopleJSON
    self.feedHostNames = podcastInfo.people.filter(\.isHost).map(\.name)
    self.episodeGuestNames = podcastInfo.episodePeople.mapValues { people in
      people.filter { $0.role == "guest" }.map(\.name)
    }.filter { !$0.value.isEmpty }
  }

  /// The single funnel for replacing the stored podcast snapshot. SwiftData
  /// silently ignores property observers on `@Model`, so assigning
  /// `podcastInfo` directly leaves the denormalized `title`/`rssUrl` mirrors
  /// stale — which then breaks every `#Predicate { $0.title == … }` /
  /// `{ $0.rssUrl == … }` lookup after a feed renames (downloads, AI analysis,
  /// and queue items keyed by the old title silently orphan). Always assign
  /// the podcast snapshot through here so the query mirrors stay in sync.
  /// Leaves the show as it was when its episodes can't be read.
  func applyPodcastInfo(_ info: PodcastInfo) {
    guard let modelContext else { return applyShowFields(info) }
    do {
      write(info, over: try storedEpisodes(in: modelContext), in: modelContext)
    } catch {
      Logger.episodeRows.error("Episode update failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  func applyShowFields(_ info: PodcastInfo) {
    self.feedDescription = info.podcastInfoDescription
    self.feedPeopleJSON = info.peopleJSON
    self.feedAuthor = info.author ?? ""
    self.feedLanguage = info.language
    self.feedCategory = info.category
    self.feedHostNames = info.people.filter(\.isHost).map(\.name)
    self.episodeGuestNames = info.episodePeople.mapValues { people in
      people.filter { $0.role == "guest" }.map(\.name)
    }.filter { !$0.value.isEmpty }
    self.title = info.title
    self.rssUrl = info.rssUrl
    self.imageURL = info.imageURL
    self.episodeCount = info.episodes.count
    self.latestEpisodeDate = info.episodes.lazy.compactMap(\.pubDate).max()
  }
}
