//
//  MacEpisodeCommands.swift
//  PodcastAnalyzer
//
//  Episode menu: acts on the episode page in the front window, so its
//  actions have shortcuts. Disabled when no episode page is in front.
//

#if os(macOS)
import SwiftUI

extension FocusedValues {
  /// The episode the front window's page is showing.
  @Entry var focusedEpisode: EpisodeDetailViewModel?
}

struct MacEpisodeCommands: Commands {
  @FocusedValue(\.focusedEpisode) private var episode

  var body: some Commands {
    CommandMenu("Episode") {
      Button("Play Episode") { episode?.playAction() }
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(episode == nil)

      Divider()

      Button(episode?.isStarred == true ? "Unstar Episode" : "Star Episode") { episode?.toggleStar() }
        .keyboardShortcut("s")
        .disabled(episode == nil)

      Button(episode?.isCompleted == true ? "Mark as Unplayed" : "Mark as Played") { episode?.togglePlayed() }
        .keyboardShortcut("m", modifiers: [.command, .shift])
        .disabled(episode == nil)

      Button("Download Episode") { episode?.startDownload() }
        // Not Option-Command-D: the system takes that to hide the Dock.
        .keyboardShortcut("d", modifiers: [.command, .shift])
        .disabled(episode == nil || episode?.hasLocalAudio == true)
    }
  }
}
#endif
