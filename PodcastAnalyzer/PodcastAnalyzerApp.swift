//
//  PodcastAnalyzerApp.swift
//  PodcastAnalyzer
//
//  Created by Bob on 2025/11/12.
//

import AppIntents
import OSLog
import Speech
import SwiftData
import SwiftUI
import UserNotifications
import WidgetKit
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

private let logger = Logger(subsystem: "com.podcast.analyzer", category: "App")

@main
struct PodcastAnalyzerApp: App {
  @Environment(\.scenePhase) private var scenePhase
  @State private var languageManager = LanguageManager.shared

  #if os(macOS)
  /// Owns launch and reopen. SwiftUI alone answers neither: a WindowGroup does
  /// not distinguish a login-item launch from a double-click, and it has no
  /// hook at all for "the app is already running and someone opened it again".
  @NSApplicationDelegateAdaptor private var appDelegate: MacAppDelegate
  #endif

  /// CloudKit container shared by every device signed into the same Apple ID.
  static let cloudKitContainerIdentifier = "iCloud.com.jn.PodcastAnalyzer"

  /// Lets the Mac reopen the main window with `openWindow(id:)` after the user
  /// closed it.
  static let mainWindowID = "main"

  /// True while this process is the host app for the unit tests. Tests reach
  /// the app's singletons (`setSubscribed` writes through
  /// `SubscriptionSyncCoordinator.shared`), so a host on the real stores let a
  /// test's fake feed land in the iCloud-synced subscriptions, where the app
  /// kept trying to auto-subscribe to it.
  nonisolated static let isHostingTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

  let sharedModelContainer: ModelContainer = {
    let fullSchema = Schema([
      PodcastInfoModel.self,
      PodcastEpisodeModel.self,
      EpisodeDownloadModel.self,
      EpisodeAIAnalysis.self,
      QueueItemModel.self,
      PlaybackProgressModel.self,
      EpisodeTranscriptModel.self,
      SubscribedPodcastModel.self,
    ])

    // Hosting tests: in-memory and off CloudKit, so nothing a test does
    // through the app's singletons reaches the real stores or iCloud.
    func configuration(
      _ name: String, _ schema: Schema, cloudKit: ModelConfiguration.CloudKitDatabase
    ) -> ModelConfiguration {
      ModelConfiguration(
        name, schema: schema,
        isStoredInMemoryOnly: isHostingTests,
        cloudKitDatabase: isHostingTests ? .none : cloudKit
      )
    }

    // Before the container: its first CloudKit events fire at launch, and an
    // observer added when Settings opens never sees them.
    _ = CloudSyncStatus.shared

    // Local-only store: unchanged from before. Kept off CloudKit because it
    // carries device-specific state (downloaded file paths) that would be
    // meaningless — or actively wrong — synced to another device.
    let localConfiguration = configuration(
      "local",
      Schema([
        PodcastInfoModel.self,
        PodcastEpisodeModel.self,
        EpisodeDownloadModel.self,
        EpisodeTranscriptModel.self,
      ]),
      cloudKit: .none
    )

    // CloudKit-synced store: playback progress, subscribed-podcast pointers
    // (rssUrl/title only, not the full episode blob — PodcastInfoModel's RSS
    // snapshot risks CloudKit's 1MB-per-record cap for large back-catalogs),
    // AI analyses (text JSON, comfortably under the record cap), and the Up
    // Next queue mirrored to the user's private database.
    //
    // QueueItemModel is here rather than in the local store because it is how
    // the watch app reads Up Next — the watch shares this container, and an
    // App Group would not reach it. The row is already CloudKit-legal: no
    // relationships, no #Unique, every property defaulted.
    let cloudConfiguration = configuration(
      "cloud",
      Schema([
        PlaybackProgressModel.self,
        SubscribedPodcastModel.self,
        EpisodeAIAnalysis.self,
        QueueItemModel.self,
      ]),
      cloudKit: .private(cloudKitContainerIdentifier)
    )

    do {
      return try ModelContainer(for: fullSchema, configurations: [localConfiguration, cloudConfiguration])
    } catch {
      // Upgrading the store needs about twice its size in free space. On a full
      // disk, stop and keep the library; the next launch tries again.
      let free = try? localConfiguration.url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
      if !isHostingTests, let free, free < 500_000_000 {
        fatalError("Not enough space to open the library: \(error)")
      }

      // The project intentionally ships no schema migrations — a schema change
      // is allowed to reset the local store (see CLAUDE.md). Rather than brick
      // the app on a migration failure, move the incompatible stores (and their
      // -wal/-shm sidecars) aside and rebuild from scratch. This is what makes
      // future schema changes (indexes, #Unique, new properties) safe to ship.
      //
      // Quarantine rather than delete: recovery is identical either way, but a
      // moved-aside store can still be pulled off the device and read when a
      // user reports losing data, which a deleted one cannot.
      logger.error("ModelContainer init failed, rebuilding store: \(error.localizedDescription, privacy: .public)")
      let fm = FileManager.default
      let stamp = ISO8601DateFormatter().string(from: Date.now).replacingOccurrences(of: ":", with: "-")
      for configuration in [localConfiguration, cloudConfiguration] {
        let storeURL = configuration.url
        for path in [storeURL.path, storeURL.path + "-wal", storeURL.path + "-shm"] {
          let source = URL(fileURLWithPath: path)
          guard fm.fileExists(atPath: path) else { continue }
          let quarantined = source.deletingLastPathComponent()
            .appendingPathComponent("quarantined-\(stamp)-\(source.lastPathComponent)")
          do {
            try fm.moveItem(at: source, to: quarantined)
          } catch {
            // Quarantine is best-effort — a store we cannot move must still be
            // removed, or the rebuild below fails for the same reason again.
            logger.error("Quarantine failed for \(source.lastPathComponent, privacy: .public), deleting instead: \(error.localizedDescription, privacy: .public)")
            try? fm.removeItem(at: source)
          }
        }
      }
      do {
        return try ModelContainer(for: fullSchema, configurations: [localConfiguration, cloudConfiguration])
      } catch {
        logger.error("ModelContainer rebuild failed: \(error.localizedDescription, privacy: .public)")
        fatalError("Could not create ModelContainer even after store reset: \(error)")
      }
    }
  }()

  init() {
    EpisodeRowMigration.run(in: sharedModelContainer.mainContext)

    // Configure Nuke image pipeline with persistent data cache
    configureImagePipeline()

    // Register background task for episode sync
    BackgroundSyncManager.registerBackgroundTask()

    // Containers must be wired here, not only in WindowGroup.task: on a cold
    // BGAppRefreshTask launch the scene never connects, .task never runs, and
    // performSync bails with "ModelContainer not set" — background refresh
    // silently did nothing for terminated apps. Setters are idempotent; the
    // .task calls below stay as belt-and-braces.
    BackgroundSyncManager.shared.setModelContainer(sharedModelContainer)
    DownloadManager.shared.setModelContainer(sharedModelContainer)
    TranscriptManager.shared.setModelContainer(sharedModelContainer)
    PlaybackProgressSyncCoordinator.shared.setModelContainer(sharedModelContainer)
    SubscriptionSyncCoordinator.shared.setModelContainer(sharedModelContainer)
    TranscriptStore.shared.setModelContainer(sharedModelContainer)
    DodoServer.shared.setModelContainer(sharedModelContainer)
    AppIntentsModelStore.container = sharedModelContainer
    // Same reason, for playback: the widget's play button cold-launches the
    // app in the background with no scene. Without this coordinator the
    // finished episode was never marked played and the saved queue never
    // restored.
    if PlaybackStateCoordinator.shared == nil {
      _ = PlaybackStateCoordinator(modelContext: sharedModelContainer.mainContext)
    }
    // Before anything reads Up Next or the current episode: a background
    // launch has no view to restore them, and the watch, Siri and the widget
    // would otherwise see an empty queue and treat it as real.
    AudioManager.shared.restoreLastEpisode()
    #if os(iOS)
    PhoneWatchSession.shared.setModelContainer(sharedModelContainer)
    PhoneWatchSession.shared.activate()
    #endif

    // Show new-episode banners in foreground + route taps to episode detail.
    UNUserNotificationCenter.current().delegate = NotificationTapDelegate.shared
    NewEpisodeNotification.registerCategory()

    // Eagerly start NWPathMonitor at launch. NetworkMonitor.shared is lazy
    // (singleton), and its `isConnected` defaults to false until the first
    // path update fires — touching it here kicks off monitoring during init
    // so playback gating later sees an accurate value.
    _ = NetworkMonitor.shared

    // Activation policy is deliberately not touched here. Setting .accessory
    // during init — before any window exists — hid the app on every launch,
    // including the ones the user asked for. MacAppDelegate decides it from
    // the launch reason instead.
  }

  /// Set after a ".dodotranscript" file import attempt; drives the result alert.
  @State private var transcriptImportMessage: String?
  /// Why a link from the "Open in DoDo" share extension could not be opened.
  /// Without it the app came forward and silently did nothing.
  @State private var sharedLinkError: String?

  #if os(iOS)
  /// A scanned DoDo Server; opens its settings, filled in.
  @State private var pairingOffer: DodoServer.Offer?
  #endif

  var body: some Scene {
    WindowGroup(id: Self.mainWindowID) {
      ContentView()
        .alert("Transcript Import", item: $transcriptImportMessage) { _ in
          Button("OK", role: .cancel) {}
        } message: { message in
          Text(message)
        }
        .alert("Can't Open Link", item: $sharedLinkError) { _ in
          Button("OK", role: .cancel) {}
        } message: { message in
          Text(message)
        }
        #if os(iOS)
        .sheet(item: $pairingOffer) { offer in
          NavigationStack { DodoServerSettingsView(offer: offer) }
        }
        #endif
        // After the alerts, so their titles follow the in-app language too.
        .environment(\.locale, languageManager.locale)
        .task {
          BackgroundSyncManager.shared.setModelContainer(sharedModelContainer)

          // Start foreground sync if enabled
          if BackgroundSyncManager.shared.isBackgroundSyncEnabled {
            BackgroundSyncManager.shared.startForegroundSync()
            BackgroundSyncManager.shared.scheduleBackgroundRefresh()
          }

          // Deferred: non-critical managers initialized after first frame
          PodcastImportManager.shared.setModelContainer(sharedModelContainer)
          NotificationNavigationManager.shared.setModelContainer(sharedModelContainer)
          DownloadManager.shared.setModelContainer(sharedModelContainer)
          TranscriptManager.shared.setModelContainer(sharedModelContainer)

          // Opt-in cleanup of finished episodes (24h grace; see sweep docs).
          DownloadManager.shared.sweepPlayedDownloads()
          TranscriptManager.shared.catchUpAutoTranscripts()

          // Force Siri to re-read AppShortcut phrases + suggested entities so
          // phrase mappings stay current after a fresh install or app update.
          // Cheap to call; no-op on Siri's side if nothing changed.
          PodcastAnalyzerShortcuts.updateAppShortcutParameters()

          // Request critical permissions early so they don't interrupt mid-session.
          // Only for users who already finished onboarding — new users grant these
          // deliberately on the onboarding Permissions page, so don't ambush them
          // with system prompts on first launch.
          #if os(iOS)
          if UserDefaults.standard.bool(forKey: Constants.hasCompletedOnboardingKey) {
            // Speech recognition (used by on-device transcription).
            // Must be detached: requestAuthorization delivers its callback on a non-main
            // thread, which would crash under Swift 6 MainActor isolation if called inline.
            Task.detached(priority: .utility) {
              SFSpeechRecognizer.requestAuthorization { _ in }
            }
            // Notification permission if enabled in settings
            if BackgroundSyncManager.shared.isNotificationsEnabled {
              BackgroundSyncManager.shared.requestNotificationPermission()
            }
            // Trigger paste permission prompt (used by AI Shortcuts clipboard fallback)
            _ = UIPasteboard.general.hasStrings
          }
          #endif

          // Register low-memory warning handler to clear caches. Lives as long
          // as the app, so the observer token is intentionally not kept.
          #if os(iOS)
          // swiftlint:disable:next discarded_notification_center_observer
          _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
          ) { _ in
            Task { @MainActor in
              ImageCacheUtility.clearAllCache()
              logger.warning("Low memory warning: cleared image cache")
            }
          }
          #endif
        }
        .onOpenURL { url in
          // Handle URL callbacks from Shortcuts
          handleIncomingURL(url)
        }
        #if os(macOS)
        // Let the open window take deep links. Without this every widget tap,
        // share-extension link or Shortcuts callback opened another window.
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        #endif
    }
    .modelContainer(sharedModelContainer)
    #if os(iOS)
    // Downloads that finish while the app isn't running launch it for this.
    .backgroundTask(.urlSession(DownloadManager.sessionIdentifier)) {
      await DownloadManager.shared.finishBackgroundEvents()
    }
    #endif
    #if os(macOS)
    .commands {
      SidebarCommands()
      MacPlaybackCommands()
      MacEpisodeCommands()
      MacWindowCommands()
    }
    // MacAppDelegate decides at launch whether a window opens, so a login-item
    // launch can stay in the menubar.
    .defaultLaunchBehavior(.suppressed)
    #endif
    .onChange(of: scenePhase) { _, newPhase in
      // In diagnostic reports this marks where iOS may have suspended work
      // (a "stalled" transcript right after a background stretch, say).
      logger.notice("Scene phase: \(String(describing: newPhase), privacy: .public)")
      switch newPhase {
      case .active:
        // Opt-in cleanup of finished episodes (self-throttled to hourly).
        DownloadManager.shared.sweepPlayedDownloads()
        // Re-anchor the app icon badge to the inbox's unread count. Also clears
        // badges stranded by older builds that set but never cleared them.
        NotificationInbox.shared.syncBadge()
        // Force widget to re-read latest playback data every time app becomes active
        WidgetCenter.shared.reloadAllTimelines()
        TranscriptManager.shared.resumeRunningInBackground()
        Task { await DodoServer.shared.sync() }
        // Start foreground sync
        if BackgroundSyncManager.shared.isBackgroundSyncEnabled {
          BackgroundSyncManager.shared.startForegroundSync()
        }
      case .background:
        // Land any debounced Up Next queue write before the process can be
        // suspended and lose it.
        PlaybackStateCoordinator.shared?.flushQueueWrites(AudioManager.shared.queue)
        // Follows, unfollows and stars of this session reach Spotlight here.
        Task { await SpotlightIndexer.reindexAll() }
        #if os(iOS)
        PhoneWatchSession.shared.refreshLibrary()
        DodoServer.shared.syncBeforeSuspension()
        #endif
        // App going to background - stop foreground timer, schedule background task
        BackgroundSyncManager.shared.stopForegroundSync()
        if BackgroundSyncManager.shared.isBackgroundSyncEnabled {
          BackgroundSyncManager.shared.scheduleBackgroundRefresh()
        }
        // Export this session's os.log entries to Documents/Logs now, while the
        // process is still alive. OSLogStore(.currentProcessIdentifier) can only
        // see the current process, so this must run at the end of a session — not
        // at launch, when nothing has been logged yet.
        PersistentLogService.shared.exportLogsInBackground()
        // Flush playback progress to iCloud immediately rather than waiting on
        // the throttle window — otherwise another device could see a stale
        // "continue listening" position for up to 30s after backgrounding.
        // Only while playing: a paused episode already pushed on pause/seek, and
        // re-posting its in-memory position here stamps it "newest" — so a device
        // that merely had the episode loaded overwrote progress made elsewhere.
        if AudioManager.shared.isPlaying {
          AudioManager.shared.syncPlaybackProgressNow()
        }
      case .inactive:
        break
      @unknown default:
        break
      }
    }

    // macOS Settings window (Cmd+,)
    #if os(macOS)
    Settings {
      MacSettingsView()
        .environment(\.locale, languageManager.locale)
    }
    .modelContainer(sharedModelContainer)
    #endif
  }

  private func handleIncomingURL(_ url: URL) {
    logger.info("Received URL: \(url.absoluteString)")

    // ".dodotranscript" file from another DoDo install (AirDrop, WhatsApp…).
    if url.pathExtension == TranscriptStore.shareFileExtension {
      let accessing = url.startAccessingSecurityScopedResource()
      defer { if accessing { url.stopAccessingSecurityScopedResource() } }
      do {
        let data = try Data(contentsOf: url)
        let (podcast, episode) = try TranscriptStore.shared.importShareFile(data: data)
        transcriptImportMessage = String(
          format: String.appLocalized("Transcript for “%@” (%@) imported."), episode, podcast)
      } catch {
        logger.error("Transcript import failed: \(error.localizedDescription, privacy: .public)")
        transcriptImportMessage = String(
          format: String.appLocalized("Couldn't import transcript: %@"), error.localizedDescription)
      }
      return
    }

    // Handle widget deep links
    if url.scheme == "podcastanalyzer" {
      Task { @MainActor in
        switch url.host {
        case "import-podcasts":
          // Callback from "ApplePodcast To PodcastAnalyzer" shortcut.
          // Expected format: podcastanalyzer://import-podcasts?rssURLs=url1,url2,...
          // Importing *is* completing setup — land on the home screen, not back
          // on the onboarding page the user launched the shortcut from.
          UserDefaults.standard.set(true, forKey: Constants.hasCompletedOnboardingKey)
          if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
             let rawValue = components.queryItems?.first(where: { $0.name == "rssURLs" })?.value {
            let rssURLs = rawValue
              .components(separatedBy: CharacterSet(charactersIn: ",\n"))
              .map { $0.trimmingCharacters(in: .whitespaces) }
              .filter { !$0.isEmpty }
            if !rssURLs.isEmpty {
              await PodcastImportManager.shared.importPodcasts(from: rssURLs)
            }
          }

        case "episode":
          // Widget tap with audio URL: podcastanalyzer://episode?audio=<encoded_url>
          if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
             let audioParam = components.queryItems?.first(where: { $0.name == "audio" })?.value {
            NotificationNavigationManager.shared.navigateToEpisode(audioURL: audioParam)
          }
        case "episodedetail":
          // Widget background tap: navigate to episode detail screen
          if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let params = Dictionary(
              uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
              }
            )
            NotificationNavigationManager.shared.navigateToEpisodeDetail(
              title: params["title"] ?? "",
              podcastTitle: params["podcast"] ?? "",
              audioURL: params["audio"] ?? "",
              imageURL: params["image"] ?? ""
            )
          }
        case "pair-server":
          // The QR code on a DoDo Server's page: podcastanalyzer://pair-server?url=<address>&code=<code>
          #if os(iOS)
          pairingOffer = DodoServer.Offer(url)
          #endif
        case "open-shared-link":
          // "Open in DoDo" share extension: podcastanalyzer://open-shared-link?url=<shared link>
          if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
             let shared = components.queryItems?.first(where: { $0.name == "url" })?.value {
            sharedLinkError = await openSharedApplePodcastsLink(shared)
          }
        case "expandplayer":
          // Widget tap: open expanded player directly
          NotificationNavigationManager.shared.requestExpandPlayer()
        case "nowplaying":
          // Navigate to currently playing episode
          NotificationNavigationManager.shared.navigateToNowPlaying()
        case "library":
          // Just open the app to library (no specific navigation needed)
          break
        default:
          // Fall back to Shortcuts handling
          ShortcutsAIService.shared.handleURL(url)
        }
      }
    } else {
      // Route to ShortcutsAIService for handling
      Task { @MainActor in
        ShortcutsAIService.shared.handleURL(url)
      }
    }
  }

  /// Resolve an Apple Podcasts episode link (…/podcast/name/id<podcastID>?i=<episodeID>)
  /// via the iTunes Lookup API and navigate straight to the episode detail page.
  /// Returns why it couldn't, for the alert.
  private func openSharedApplePodcastsLink(_ link: String) async -> String? {
    switch SharedPodcastLink(link) {
    case .unsupported:
      return .appLocalized("DoDo can only open Apple Podcasts episode links.")
    case .show:
      // ponytail: no show page to navigate to by Apple ID yet; add one when
      // show links turn out to be common.
      return .appLocalized("This is a show link. Share a single episode to open it in DoDo.")
    case .episode(let podcastID, let episodeID):
      do {
        let episodes = try await ApplePodcastService().fetchEpisodes(for: podcastID)
        guard let episode = episodes.first(where: { $0.trackId == episodeID }) else {
          logger.warning("Episode \(episodeID) not found in lookup for podcast \(podcastID)")
          return .appLocalized("Couldn't find this episode. It may be too old to look up.")
        }
        NotificationNavigationManager.shared.navigateToEpisodeDetail(
          title: episode.trackName,
          podcastTitle: episode.collectionName ?? "",
          audioURL: episode.episodeUrl ?? episode.previewUrl ?? "",
          imageURL: episode.artworkUrl600 ?? episode.artworkUrl160 ?? ""
        )
        return nil
      } catch {
        logger.error("Failed to resolve shared episode link: \(error.localizedDescription)")
        return .appLocalized("Couldn't open this link. Check your connection and try again.")
      }
    }
  }
}
