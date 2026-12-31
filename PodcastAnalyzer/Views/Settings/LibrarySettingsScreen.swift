//
//  LibrarySettingsScreen.swift
//  PodcastAnalyzer
//
//  Library management destinations: subscriptions, listening stats, and storage.
//

import SwiftUI

struct LibrarySettingsScreen: View {
  var body: some View {
    List {
      Section {
        NavigationLink(value: SettingsRoute.subscriptions) {
          SettingsRowLabel(title: "Subscriptions", systemImage: "square.stack.3d.up.fill", tint: .green)
        }

        NavigationLink(value: SettingsRoute.listeningStats) {
          SettingsRowLabel(title: "Listening Stats", systemImage: "chart.bar.fill", tint: .pink)
        }

        NavigationLink(value: SettingsRoute.storage) {
          SettingsRowLabel(title: "Storage", systemImage: "externaldrive.fill", tint: .gray)
        }
      }
    }
    .navigationTitle("Library")
    .platformToolbarTitleDisplayMode()
  }
}
