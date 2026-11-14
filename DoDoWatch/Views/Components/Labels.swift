//
//  Labels.swift
//  DoDoWatch
//
//  The two label shapes the watch's lists use.
//

import SwiftUI

/// Tinted symbol, then title: menu rows such as Home and Library.
struct MenuLabel: View {
  let title: LocalizedStringKey
  let systemImage: String

  init(_ title: LocalizedStringKey, systemImage: String) {
    self.title = title
    self.systemImage = systemImage
  }

  var body: some View {
    Label {
      Text(title)
    } icon: {
      Image(systemName: systemImage)
        .foregroundStyle(.tint)
    }
  }
}

/// Title leading, symbol trailing: the action-row shape of the system sheets.
struct ActionLabel: View {
  let title: LocalizedStringKey
  let systemImage: String

  init(_ title: LocalizedStringKey, systemImage: String) {
    self.title = title
    self.systemImage = systemImage
  }

  var body: some View {
    HStack {
      Text(title)
      Spacer()
      Image(systemName: systemImage)
        .accessibilityHidden(true)
    }
  }
}
