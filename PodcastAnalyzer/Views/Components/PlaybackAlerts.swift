//
//  PlaybackAlerts.swift
//  PodcastAnalyzer
//
//  Alerts for playback, queue and download problems that services post as notifications.
//

import SwiftUI

private struct PlaybackAlerts: ViewModifier {
  /// Carries its own title so one alert can serve every such notification
  /// instead of stacking a modifier per message kind.
  ///
  /// LocalizedStringResource, not String: a String title takes Text's
  /// StringProtocol path and is never localized.
  @State private var playbackAlert: (title: LocalizedStringResource, message: String)?

  func body(content: Content) -> some View {
    content
      .task {
        for await notification in NotificationCenter.default.notifications(
          named: .audioPlaybackUnavailable)
        {
          if let message = notification.userInfo?["message"] as? String {
            playbackAlert = (title: "Can't Play Episode", message: message)
          }
        }
      }
      .task {
        // Adding to a full queue used to no-op silently, which reads as a broken
        // menu item rather than a limit.
        for await notification in NotificationCenter.default.notifications(
          named: .queueLimitReached)
        {
          if let message = notification.userInfo?["message"] as? String {
            playbackAlert = (title: "Queue Is Full", message: message)
          }
        }
      }
      .task {
        for await notification in NotificationCenter.default.notifications(named: .downloadFailed) {
          if let message = notification.userInfo?["message"] as? String {
            playbackAlert = (title: "Download Failed", message: message)
          }
        }
      }
      .alert(playbackAlert?.title ?? "", item: $playbackAlert) { _ in
        Button("OK", role: .cancel) {}
      } message: { alert in
        Text(alert.message)
      }
  }
}

extension View {
  func playbackAlerts() -> some View {
    modifier(PlaybackAlerts())
  }
}
