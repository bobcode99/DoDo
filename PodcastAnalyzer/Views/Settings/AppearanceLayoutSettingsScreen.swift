//
//  AppearanceLayoutSettingsScreen.swift
//  PodcastAnalyzer
//
//  Row, card, button, and grid layout controls pushed from Appearance settings.
//

import SwiftUI

struct AppearanceLayoutSettingsScreen: View {
  @AppStorage(EpisodeRowAppearanceDefaults.edgeKey)
  private var playButtonEdge = EpisodeRowPlayButtonEdge.leading.rawValue
  @AppStorage(EpisodeRowAppearanceDefaults.sizeKey)
  private var playButtonSize = EpisodeRowPlayButtonSize.medium.rawValue

  @AppStorage(LibraryGridAppearanceDefaults.columnsKey)
  private var libraryGridColumns = LibraryGridColumns.two.rawValue

  @AppStorage(UpNextCardSize.storageKey)
  private var upNextCardSize = UpNextCardSize.standard.rawValue

  @AppStorage(JumpToPlayingCorner.storageKey)
  private var jumpToPlayingCorner = JumpToPlayingCorner.bottomTrailing.rawValue

  var body: some View {
    List {
      Section {
        Picker("Play Button", selection: $playButtonEdge) {
          ForEach(EpisodeRowPlayButtonEdge.allCases) { edge in
            Text(edge.titleKey).tag(edge.rawValue)
          }
        }
        #if os(iOS)
        .pickerStyle(.menu)
        #endif

        Picker("Play Button Size", selection: $playButtonSize) {
          ForEach(EpisodeRowPlayButtonSize.allCases) { size in
            Text(size.titleKey).tag(size.rawValue)
          }
        }
        #if os(iOS)
        .pickerStyle(.menu)
        #endif
      } header: {
        Text("Episode Rows")
      } footer: {
        Text("The ••• menu takes the opposite side. A larger play button is easier to hit while walking.")
      }

      Section {
        Picker("Card Size", selection: $upNextCardSize) {
          ForEach(UpNextCardSize.allCases) { size in
            Text(size.titleKey).tag(size.rawValue)
          }
        }
        #if os(iOS)
        .pickerStyle(.segmented)
        .labelsHidden()
        #endif
      } header: {
        Text("Card Size")
      } footer: {
        Text("For Up Next and the category rows on Home. Larger cards have bigger artwork and are easier to tap.")
      }

      Section {
        Picker("Jump to Playing Button", selection: $jumpToPlayingCorner) {
          ForEach(JumpToPlayingCorner.allCases) { corner in
            Text(corner.titleKey).tag(corner.rawValue)
          }
        }
      } header: {
        Text("Transcript")
      } footer: {
        Text("Where the button that scrolls back to the playing line sits.")
      }

      Section {
        Picker("Grid Columns", selection: $libraryGridColumns) {
          ForEach(LibraryGridColumns.allCases) { columns in
            Text(columns.titleKey).tag(columns.rawValue)
          }
        }
        #if os(iOS)
        .pickerStyle(.segmented)
        #endif
      } header: {
        Text("Library")
      } footer: {
        Text("More columns fit more shows on screen at once, at a smaller artwork size. Wide screens add extra columns.")
      }
    }
    .navigationTitle("Layout")
    .platformToolbarTitleDisplayMode()
  }
}
