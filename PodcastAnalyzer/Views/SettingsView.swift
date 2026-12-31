//
//  SettingsView.swift
//  PodcastAnalyzer
//
//  Category list for iOS Settings, pushed from the Home toolbar. Common
//  controls stay one tap away while power-user engines, vocabulary tuning, and
//  AI provider configuration live under Advanced.
//

import SwiftData
import SwiftUI

struct SettingsView: View {
  @State private var viewModel = SettingsViewModel()
  @Environment(\.modelContext) private var modelContext

  private var syncManager: BackgroundSyncManager { .shared }

  var body: some View {
    List {
      Section {
        NavigationLink(value: SettingsRoute.playback) {
          SettingsRowLabel(
            title: "Playback",
            systemImage: "play.fill",
            tint: .orange,
            value: Text(verbatim: Formatters.formatSpeed(viewModel.defaultPlaybackSpeed))
          )
        }

        NavigationLink(value: SettingsRoute.downloadsNotifications) {
          SettingsRowLabel(
            title: "Downloads & Notifications",
            systemImage: "arrow.down.circle.fill",
            tint: .blue,
            value: syncManager.isBackgroundSyncEnabled ? Text("On") : Text("Off")
          )
        }

        NavigationLink(value: SettingsRoute.transcriptsTranslation) {
          SettingsRowLabel(
            title: "Transcripts & Translation",
            systemImage: "text.quote",
            tint: .teal,
            value: Text(verbatim: SubtitleSettingsManager.shared.targetLanguage.displayName)
          )
        }
      }

      Section {
        NavigationLink(value: SettingsRoute.appearance) {
          SettingsRowLabel(title: "Appearance", systemImage: "paintbrush.fill", tint: .brown)
        }

        NavigationLink(value: SettingsRoute.library) {
          SettingsRowLabel(title: "Library", systemImage: "books.vertical.fill", tint: .green)
        }

        #if os(iOS)
        if PhoneWatchSession.shared.isPaired {
          NavigationLink(value: SettingsRoute.appleWatch) {
            SettingsRowLabel(title: "Apple Watch", systemImage: "applewatch", tint: .red)
          }
        }
        #endif
      }

      Section {
        NavigationLink(value: SettingsRoute.general) {
          SettingsRowLabel(title: "General", systemImage: "gear", tint: .secondary)
        }

        NavigationLink(value: SettingsRoute.advanced) {
          SettingsRowLabel(title: "Advanced", systemImage: "slider.horizontal.3", tint: .purple)
        }
      }
    }
    #if os(iOS)
    .listStyle(.insetGrouped)
    #else
    .listStyle(.sidebar)
    #endif
    .navigationTitle("Settings")
    .platformToolbarTitleDisplayMode()
    .navigationDestination(for: SettingsRoute.self) { route in
      destination(for: route)
    }
    .onAppear {
      viewModel.checkTranscriptModelStatus()
      WhisperModelManager.shared.checkAllModelStatuses()
    }
  }
}

extension SettingsView {
  @ViewBuilder
  fileprivate func destination(for route: SettingsRoute) -> some View {
    switch route {
    case .playback: PlaybackSettingsScreen(viewModel: viewModel)
    case .downloadsNotifications: DownloadsNotificationsSettingsScreen()
    case .transcriptsTranslation: TranscriptsTranslationSettingsScreen(viewModel: viewModel)
    case .appearance: AppearanceSettingsScreen(viewModel: viewModel)
    case .layout: AppearanceLayoutSettingsScreen()
    case .library: LibrarySettingsScreen()
    case .general: GeneralSettingsScreen(viewModel: viewModel)
    case .advanced: AdvancedSettingsScreen(viewModel: viewModel)
    case .aiAnalysis: AISettingsView()
    case .subscriptions: SubscriptionsSettingsScreen(viewModel: viewModel)
    case .listeningStats: ListeningStatsView()
    case .storage: DataManagementView()
    case .autoDownloadShows: AutoDownloadShowsView()
    case .notifyShows: NotifyShowsView()
    case .autoTranscription: AutoTranscribeManagementView()
    case .transcriptContext: TranscriptContextManagementView()
    #if os(iOS)
    case .appleWatch: AppleWatchSettingsView()
    #endif
    #if DEBUG
    case .shortcutsDebug: ShortcutsDebugView()
    #endif
    }
  }
}

#Preview {
  NavigationStack {
    SettingsView()
  }
}
