//
//  EpisodeMenuActions.swift
//  PodcastAnalyzer
//
//  The one episode menu: long press and ••• on every row and card, and the
//  episode page's toolbar.
//

import SwiftUI

struct EpisodeMenuActions: View {
  /// The show's page, for places that aren't already on it. A closure, so the
  /// lookup waits until the menu opens. Nil hides the item, and so does a nil answer.
  var goToShow: (() -> PodcastBrowseRoute?)?

  let isStarred: Bool
  let isCompleted: Bool
  let downloadState: DownloadState
  let audioURL: String?

  let onToggleStar: () -> Void
  let onTogglePlayed: () -> Void
  let onDownload: () -> Void
  let onCancelDownload: () -> Void
  let onDeleteDownload: () -> Void
  let onShare: () -> Void
  /// Nil for the playing episode, which can't be queued.
  var onPlayNext: (() -> Void)?
  /// Nil for one that is playing or already queued.
  var onAddToQueue: (() -> Void)?

  /// "Remove from Up Next", for a row of the Up Next list.
  var onRemoveFromUpNext: (() -> Void)?
  /// "Remove from Queue", for an episode that is queued.
  var onRemoveFromQueue: (() -> Void)?
  /// "Not Interested". Hides the episode from the Up Next *suggestions* without
  /// marking it played or touching the queue; playing it brings it back.
  var onDismissSuggestion: (() -> Void)?

  var body: some View {
    if let route = goToShow?() {
      NavigationLink(value: route) {
        Label("Go to Show", systemImage: "square.stack")
      }

      Divider()
    }

    if audioURL != nil {
      if let onPlayNext {
        Button(action: onPlayNext) {
          Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
      }

      if let onAddToQueue {
        Button(action: onAddToQueue) {
          Label("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
        }
      }

      if onPlayNext != nil || onAddToQueue != nil {
        Divider()
      }
    }

    Button(action: onToggleStar) {
      Label(
        isStarred ? "Unstar" : "Star",
        systemImage: isStarred ? "star.fill" : "star"
      )
    }

    Button(action: onTogglePlayed) {
      Label(
        isCompleted ? "Mark as Unplayed" : "Mark as Played",
        systemImage: isCompleted ? "arrow.counterclockwise" : "checkmark.circle"
      )
    }

    Divider()

    downloadActions

    if audioURL != nil {
      Divider()

      Button(action: onShare) {
        Label("Share Episode", systemImage: "square.and.arrow.up")
      }
    }

    removeActions
  }

  /// Different removals, deliberately worded apart: one label for all of them
  /// would not say which list it acts on.
  @ViewBuilder
  private var removeActions: some View {
    if onRemoveFromUpNext != nil || onRemoveFromQueue != nil || onDismissSuggestion != nil {
      Divider()
    }

    if let onRemoveFromUpNext {
      Button(role: .destructive, action: onRemoveFromUpNext) {
        Label("Remove from Up Next", systemImage: "text.badge.minus")
      }
    }

    if let onRemoveFromQueue {
      Button(role: .destructive, action: onRemoveFromQueue) {
        Label("Remove from Queue", systemImage: "text.badge.minus")
      }
    }

    if let onDismissSuggestion {
      Button(action: onDismissSuggestion) {
        Label("Not Interested", systemImage: "minus.circle")
      }
    }
  }

  @ViewBuilder
  private var downloadActions: some View {
    switch downloadState {
    case .notDownloaded:
      Button(action: onDownload) {
        Label("Download", systemImage: "arrow.down.circle")
      }
      .disabled(audioURL == nil)

    case .downloading:
      Button(action: onCancelDownload) {
        Label("Cancel Download", systemImage: "xmark.circle")
      }

    case .finishing:
      Label("Saving...", systemImage: "arrow.down.circle.dotted")

    case .downloaded:
      Button(role: .destructive, action: onDeleteDownload) {
        Label("Delete Download", systemImage: "trash")
      }

    case .failed:
      Button(action: onDownload) {
        Label("Retry Download", systemImage: "arrow.clockwise")
      }
    }
  }
}
