//
//  HomeSectionHeader.swift
//  PodcastAnalyzer
//
//  The title of a Home or Top Charts section.
//

import SwiftUI

enum HomeLayout {
  #if os(macOS)
  static let inset: CGFloat = 24
  #else
  static let inset: CGFloat = 16
  #endif
}

/// With a `route` the title opens the full list and shows a chevron.
struct HomeSectionHeader<Route: Hashable>: View {
  let title: Text
  var subtitle: Text?
  var isLoading = false
  let route: Route?

  var body: some View {
    HStack {
      Group {
        if let route {
          NavigationLink(value: route) {
            label
              // The title line is about 28 pt; this makes the target 44 without
              // moving the content below it.
              .contentShape(Rectangle().inset(by: -8))
          }
          .buttonStyle(.plain)
        } else {
          label
        }
      }
      .accessibilityAddTraits(.isHeader)

      if isLoading {
        Spacer()
        ProgressView().controlSize(.small)
      }
    }
    .padding(.horizontal, HomeLayout.inset)
  }

  private var label: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 4) {
        title
          .font(.title2)
          .bold()
        if route != nil {
          Image(systemName: "chevron.forward")
            .font(.title3.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
      }
      subtitle?
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
  }
}
