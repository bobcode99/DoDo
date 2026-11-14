//
//  DoDoWatchApp.swift
//  DoDoWatch
//
//  The watch app is standalone: it reads the same CloudKit private database the
//  iPhone and Mac write to, so subscriptions, playback progress and Up Next
//  arrive without the phone being involved. WatchConnectivity is reserved for
//  the two things CloudKit is too slow for — mirroring what is playing right
//  now, and driving the phone as a remote.
//
//  An App Group would not work here: those are per-device, so the widget's
//  transport (WidgetDataManager) stops at the phone.
//

import SwiftData
import SwiftUI

@main
struct DoDoWatchApp: App {
  @WKApplicationDelegateAdaptor private var appDelegate: WatchAppDelegate

  /// Matches the identifier in `PodcastAnalyzerApp.cloudKitContainerIdentifier`.
  /// Same container, same records — that is the whole sync design.
  static let cloudKitContainerIdentifier = "iCloud.com.jn.PodcastAnalyzer"

  let sharedModelContainer: ModelContainer = {
    let cloudSchema = Schema([
      PlaybackProgressModel.self,
      SubscribedPodcastModel.self,
      QueueItemModel.self,
    ])
    let fullSchema = Schema([
      PlaybackProgressModel.self,
      SubscribedPodcastModel.self,
      QueueItemModel.self,
      WatchDownloadModel.self,
    ])

    // Pinned, not left to `.automatic`. That default means "the first app group
    // in the entitlements", so adding the App Group the complication needs
    // silently moved both stores into the group container — and the recovery
    // path below, which deletes by path, was then looking in the wrong place.
    // The complication reads UserDefaults, never SwiftData, so the group buys
    // these stores nothing.
    let storeDirectory = URL.applicationSupportDirectory
    try? FileManager.default.createDirectory(
      at: storeDirectory, withIntermediateDirectories: true)

    // Downloads stay off CloudKit for the same reason the phone keeps
    // localAudioPath out of its synced store: a file path from one device is
    // meaningless on another.
    let localConfiguration = ModelConfiguration(
      "local",
      schema: Schema([WatchDownloadModel.self]),
      isStoredInMemoryOnly: false,
      groupContainer: .none,
      cloudKitDatabase: .none
    )

    // A subset of the phone's `cloudConfiguration` (PodcastAnalyzerApp.swift):
    // same container and same store name, minus `EpisodeAIAnalysis`, which the
    // watch has no screen for and which would drag the whole AI provider stack
    // into this target. CloudKit record types are per-model and additive, so
    // the phone keeps syncing analyses while the watch simply ignores them.
    let cloudConfiguration = ModelConfiguration(
      "cloud",
      schema: cloudSchema,
      isStoredInMemoryOnly: false,
      groupContainer: .none,
      cloudKitDatabase: .private(cloudKitContainerIdentifier)
    )

    do {
      return try ModelContainer(
        for: fullSchema, configurations: [localConfiguration, cloudConfiguration])
    } catch {
      // Same bargain as the phone: this project ships no migrations, so a
      // schema change is allowed to discard the local copy and re-download it
      // from CloudKit rather than refuse to launch. Cheaper here than on the
      // phone — the cloud store is a mirror, and the local store only tracks
      // downloads, which can be fetched again.
      for stem in ["cloud.store", "local.store"] {
        for name in [stem, "\(stem)-wal", "\(stem)-shm"] {
          try? FileManager.default.removeItem(at: storeDirectory.appending(path: name))
        }
      }
      do {
        return try ModelContainer(
          for: fullSchema, configurations: [localConfiguration, cloudConfiguration])
      } catch {
        fatalError("Could not create ModelContainer even after store reset: \(error)")
      }
    }
  }()

  init() {
    // The player writes progress from outside the view tree, so it needs the
    // container handed to it rather than an @Environment context.
    WatchProgressStore.shared.setModelContainer(sharedModelContainer)
    WatchDownloadManager.shared.setModelContainer(sharedModelContainer)
    // Here rather than in a view: a background launch (refresh, finished
    // download) builds no UI, and still needs the phone's download list.
    WatchSessionManager.shared.activate()
  }

  var body: some Scene {
    WindowGroup {
      RootView()
    }
    .modelContainer(sharedModelContainer)
  }
}
