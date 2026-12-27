//
//  PodcastSettingsView.swift
//  PodcastAnalyzer
//
//  Every per-show setting on one sheet. Global settings stay the default;
//  these override them for one show. Changes apply as they are made.
//

import SwiftData
import SwiftUI

struct PodcastSettingsView: View {
  @Bindable var podcast: PodcastInfoModel
  /// Runs after the episode filter is saved, so the episode list can show it.
  var onFilterSave: (() -> Void)?

  @Environment(\.modelContext) private var modelContext
  @Environment(\.dismiss) private var dismiss
  @State private var showFilter = false
  @State private var offerBackfill = false

  private static let speedChoices: [Float] = [0, 0.8, 1.0, 1.2, 1.5, 1.75, 2.0]

  /// A `Text` per branch: a ternary mixing the literal and a `String` is
  /// a `String`, which `Text` shows verbatim without localizing "Use Default".
  private func speedLabel(_ choice: Float) -> Text {
    choice == 0 ? Text("Use Default") : Text(verbatim: Formatters.formatSpeed(choice))
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Toggle("Notifications", isOn: $podcast.notifyNewEpisodes)
        }

        Section("Episode Order") {
          Picker("Episode Order", selection: $podcast.episodesOldestFirst) {
            Text("Newest First").tag(false)
            Text("Oldest First").tag(true)
          }
          .pickerStyle(.inline)
          .labelsHidden()
        }

        Section {
          Picker("Auto Download", selection: autoDownload) {
            ForEach([AutoDownloadPolicy.useDefault] + AutoDownloadPolicy.choices, id: \.self) { policy in
              Text(policy.displayName).tag(policy)
            }
          }
          #if os(iOS)
          .pickerStyle(.navigationLink)
          #endif
          Button("Episode Filter…") { showFilter = true }
        } header: {
          Text("Downloads")
        } footer: {
          Text("Older auto-downloads are removed to keep only what you choose. Starred and manually downloaded episodes are never removed.")
        }

        Section {
          Picker("Add to queue", selection: autoAddToQueue) {
            ForEach(AutoAddToQueueSetting.allCases, id: \.self) { setting in
              Text(setting.displayName).tag(setting)
            }
          }
          Toggle("Auto-transcribe new episodes", isOn: autoTranscribe)
          if DodoServer.shared.isPaired, podcast.autoTranscribeNewEpisodes {
            Toggle("Auto-analyze new episodes", isOn: autoAnalyze)
          }
        } header: {
          Text("New episodes")
        }

        Section {
          Picker("Speed", selection: speed) {
            ForEach(Self.speedChoices, id: \.self) { choice in
              speedLabel(choice).tag(choice)
            }
          }
          Stepper("Skip first \(podcast.skipIntroSeconds)s", value: $podcast.skipIntroSeconds, in: 0...300, step: 5)
          Stepper("Skip last \(podcast.skipOutroSeconds)s", value: $podcast.skipOutroSeconds, in: 0...600, step: 5)
        } header: {
          Text("Playback")
        } footer: {
          Text("Skipping applies to episodes you start fresh. Resuming returns you to where you left off.")
        }
      }
      .navigationTitle(podcast.title)
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close", systemImage: "xmark") { dismiss() }
        }
      }
      .onDisappear { modelContext.saveOrLog() }
      .sheet(isPresented: $showFilter) {
        PodcastEpisodeFilterView(podcast: podcast, modelContext: modelContext, onSave: onFilterSave)
      }
      .sheet(isPresented: $offerBackfill) {
        TranscribeBackfillSheet(podcast: podcast.podcastInfo, offersNone: true)
      }
    }
  }

  /// Applies at once: downloads what the new window covers and removes
  /// auto-downloads it no longer does.
  private var autoDownload: Binding<AutoDownloadPolicy> {
    Binding(
      get: { AutoDownloadPolicy(rawValue: podcast.autoDownloadPolicyRaw) },
      set: {
        podcast.autoDownloadPolicyRaw = $0.rawValue
        modelContext.saveOrLog()
        DownloadManager.shared.pruneAutoDownloads()
        let title = podcast.title
        Task { await AutoDownloadCoordinator.shared.backfill(podcastTitle: title) }
      }
    )
  }

  private var autoAddToQueue: Binding<AutoAddToQueueSetting> {
    Binding(
      get: { AutoAddToQueueSetting(rawValue: podcast.autoAddToQueueSetting) ?? .off },
      set: { podcast.autoAddToQueueSetting = $0.rawValue }
    )
  }

  /// Turning it on offers to transcribe the episodes already out, too.
  private var autoTranscribe: Binding<Bool> {
    Binding(
      get: { podcast.autoTranscribeNewEpisodes },
      set: {
        podcast.autoTranscribeNewEpisodes = $0
        if $0 { offerBackfill = true }
      }
    )
  }

  /// Done by the user's DoDo Server, so it is offered only with one.
  private var autoAnalyze: Binding<Bool> {
    Binding(
      get: { DodoServer.shared.analyzes(feedURL: podcast.rssUrl) },
      set: { DodoServer.shared.setAnalyzes($0, feedURL: podcast.rssUrl) }
    )
  }

  /// A stored speed that isn't one of the choices reads as "Use Default",
  /// or the Picker would show a blank selection.
  private var speed: Binding<Float> {
    Binding(
      get: { Self.speedChoices.contains(podcast.playbackSpeedOverride) ? podcast.playbackSpeedOverride : 0 },
      set: { podcast.playbackSpeedOverride = $0 }
    )
  }
}
