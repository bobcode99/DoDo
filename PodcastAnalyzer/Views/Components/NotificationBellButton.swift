//
//  NotificationBellButton.swift
//  PodcastAnalyzer
//
//  Home's toolbar bell. The host presents `NotificationInboxView`.
//

import SwiftUI

struct NotificationBellButton: View {
  @Binding var showInbox: Bool

  private var unreadCount: Int { NotificationInbox.shared.unreadCount }

  var body: some View {
    Button {
      showInbox = true
    } label: {
      #if os(macOS)
      // A Mac toolbar item drops overlays, so the dot is part of the symbol.
      Label("Notifications", systemImage: unreadCount > 0 ? "bell.badge" : "bell")
      #else
      Label("Notifications", systemImage: "bell")
        .labelStyle(.iconOnly)
        .overlay(alignment: .topTrailing) {
          if unreadCount > 0 {
            Circle()
              .fill(.red)
              .frame(width: 8, height: 8)
              .offset(x: 2, y: -2)
          }
        }
      #endif
    }
    .help("Notifications")
    .accessibilityValue(unreadCount > 0 ? Text("\(unreadCount) unread") : Text(verbatim: ""))
  }
}
