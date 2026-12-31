//
//  PlaybackAlerts.swift
//  PodcastAnalyzer
//
//  Alerts for playback, queue and download problems that services post as notifications.
//

import SwiftUI

private struct PlaybackAlerts: ViewModifier {
  let isFrontmost: Bool
  /// Carries its own title so one alert can serve every such notification
  /// instead of stacking a modifier per message kind.
  ///
  /// LocalizedStringResource, not String: a String title takes Text's
  /// StringProtocol path and is never localized.
  @State private var playbackAlert: (title: LocalizedStringResource, message: String)?

  func body(content: Content) -> some View {
    content
      .task(id: isFrontmost) {
        guard isFrontmost else { return }
        for await notification in NotificationCenter.default.notifications(
          named: .audioPlaybackUnavailable)
        {
          if let message = notification.userInfo?["message"] as? String {
            let isSong = notification.userInfo?["isSong"] != nil
            playbackAlert = (title: isSong ? "Can't Play Song" : "Can't Play Episode", message: message)
          }
        }
      }
      .task(id: isFrontmost) {
        // Adding to a full queue used to no-op silently, which reads as a broken
        // menu item rather than a limit.
        guard isFrontmost else { return }
        for await notification in NotificationCenter.default.notifications(
          named: .queueLimitReached)
        {
          if let message = notification.userInfo?["message"] as? String {
            playbackAlert = (title: "Queue Is Full", message: message)
          }
        }
      }
      .task(id: isFrontmost) {
        guard isFrontmost else { return }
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
  /// Pass false while a sheet that has its own covers this view: presenting an
  /// alert under a sheet closes the sheet and loses the alert.
  func playbackAlerts(isFrontmost: Bool = true) -> some View {
    modifier(PlaybackAlerts(isFrontmost: isFrontmost))
  }
}
