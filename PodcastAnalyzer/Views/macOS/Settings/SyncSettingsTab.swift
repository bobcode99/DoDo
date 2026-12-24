//
//  SyncSettingsTab.swift
//  PodcastAnalyzer
//
//  Sync pane of the macOS Preferences window.
//

#if os(macOS)
import SwiftData
import SwiftUI

struct SyncSettingsTab: View {
  @AppStorage(AutoDownloadPolicy.globalKey) private var autoDownloadPolicy = AutoDownloadPolicy.off.rawValue
  @AppStorage("allowAutoDownloadOnBattery") private var allowAutoDownloadOnBattery = false
  @AppStorage("episodeCacheLimit") private var episodeCacheLimit = 0

  private let cacheLimitOptions = [0, 5, 10, 25, 50]

  var body: some View {
    @Bindable var syncManager = BackgroundSyncManager.shared

    Form {
      Section {
        Toggle("Enable Background Sync", isOn: $syncManager.isBackgroundSyncEnabled)

        if syncManager.isBackgroundSyncEnabled {
          Toggle("New Episode Notifications", isOn: $syncManager.isNotificationsEnabled)

          AutoDownloadPolicyPicker(raw: $autoDownloadPolicy)

          if let lastSync = syncManager.lastSyncDate {
            LabeledContent("Last Sync") {
              Text(Formatters.formatDate(lastSync, time: .shortened))
                .foregroundStyle(.secondary)
            }
          }

          Button("Sync Now") {
            Task {
              await syncManager.syncNow()
            }
          }
          .disabled(syncManager.isSyncing)
        }
      } header: {
        Text("Sync Settings")
      } footer: {
        Text("Automatically check for new episodes periodically while the app is running.")
      }

      FailingFeedsSection()

      Section {
        Toggle(isOn: $allowAutoDownloadOnBattery) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Download on Battery")
            Text("Allow auto-downloads when the Mac isn't plugged in")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        Picker("Episode Cache Limit", selection: $episodeCacheLimit) {
          ForEach(cacheLimitOptions, id: \.self) { limit in
            if limit == 0 {
              Text("Unlimited").tag(limit)
            } else {
              Text("\(limit) episodes").tag(limit)
            }
          }
        }
      } header: {
        Text("Auto-Download")
      } footer: {
        Text("To change this for one show, choose Show Settings in its context menu. The cache limit caps how many auto-downloaded episodes are kept.")
      }
    }
    .formStyle(.grouped)
    .padding()
  }
}

#endif
