//
//  LibraryQuickAccessSection.swift
//  PodcastAnalyzer
//
//  Links to the episode lists at the top of the Library tab.
//  Extracted from LibraryView so SwiftUI can diff it independently.
//

import SwiftUI

struct LibraryQuickAccessSection: View {
  /// Observed directly so the high-churn episode counts (download progress,
  /// saved/downloaded changes) re-render only these links instead of
  /// LibraryView.body and the whole podcast grid below it.
  let viewModel: LibraryViewModel

  /// Owned by LibraryView so the toolbar badge and this card present a single
  /// shared transcript-progress sheet instead of two duplicate presenters.
  @Binding var showTranscriptProgressSheet: Bool

  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  var body: some View {
    let isRegularWidth = horizontalSizeClass == .regular
    // Two columns on a wide screen, so the shows below start higher.
    let columns = isRegularWidth
      ? AnyLayout(HStackLayout(alignment: .top, spacing: 0))
      : AnyLayout(VStackLayout(spacing: 0))

    VStack(spacing: 12) {
      // Isolated subview observes TranscriptManager so progress ticks don't
      // invalidate the rest of LibraryQuickAccessSection on every update.
      TranscriptingCard(showSheet: $showTranscriptProgressSheet)

      columns {
        VStack(spacing: 0) {
          LibraryLink(route: .latest, title: "Latest Episodes", symbol: "clock.fill", tint: .tint)
          LibraryLink(.inProgress)
          LibraryLink(
            route: .saved, title: "Saved", symbol: "star.fill", tint: .yellow,
            count: viewModel.savedEpisodes.count)
          LibraryLink(
            route: .downloaded, title: "Downloaded", symbol: "arrow.down.circle.fill", tint: .green,
            count: viewModel.downloadedEpisodes.count + viewModel.downloadingEpisodes.count,
            showsDivider: !isRegularWidth)
        }
        VStack(spacing: 0) {
          LibraryLink(.history)
          LibraryLink(.transcribed)
          LibraryLink(
            value: LibraryAnalysisRoute(), title: Constants.analysisString,
            symbol: Constants.analysisIconName, tint: .pink, showsDivider: false)
        }
      }
      .background(.regularMaterial, in: .rect(cornerRadius: 12))
    }
  }
}

// MARK: - Link row

private struct LibraryLink<Value: Hashable, Tint: ShapeStyle>: View {
  let value: Value
  let title: LocalizedStringKey
  let symbol: String
  let tint: Tint
  var count: Int?
  var showsDivider = true

  @ScaledMetric(relativeTo: .body) private var iconWidth: Double = 24

  var body: some View {
    NavigationLink(value: value) {
      HStack(spacing: 8) {
        Image(systemName: symbol)
          .font(.body)
          .foregroundStyle(tint)
          .frame(width: iconWidth)
          .accessibilityHidden(true)
        Text(title)
          .font(.subheadline)
          .fontWeight(.medium)
          .foregroundStyle(.primary)
        Spacer()
        if let count {
          Text(count, format: .number)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text("\(count) episodes"))
        }
        Image(systemName: "chevron.right")
          .font(.caption)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 14)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .overlay(alignment: .bottom) {
      if showsDivider {
        // Starts under the title.
        Divider().padding(.leading, 16 + iconWidth + 8)
      }
    }
  }
}

extension LibraryLink where Value == LibrarySubpageRoute {
  init(
    route: LibrarySubpageRoute, title: LocalizedStringKey, symbol: String, tint: Tint,
    count: Int? = nil, showsDivider: Bool = true
  ) {
    self.init(
      value: route, title: title, symbol: symbol, tint: tint, count: count,
      showsDivider: showsDivider)
  }
}

extension LibraryLink where Value == LibrarySubpageRoute, Tint == Color {
  init(_ collection: LibraryEpisodeCollection, showsDivider: Bool = true) {
    self.init(
      route: .collection(collection), title: collection.title, symbol: collection.symbol,
      tint: collection.tint, showsDivider: showsDivider)
  }
}

// MARK: - Isolated transcribing card

/// Renders the "Transcribing N" card only when there are active jobs. Observing
/// `TranscriptManager.shared.activeJobs` inside this small view prevents progress
/// ticks from invalidating the parent section on every update.
private struct TranscriptingCard: View {
  @Binding var showSheet: Bool
  @State private var manager = TranscriptManager.shared

  var body: some View {
    let count = manager.activeJobCount
    if count > 0 {
      Button { showSheet = true } label: {
        HStack {
          HStack(spacing: 8) {
            Image(systemName: "waveform.badge.plus")
              .font(.body)
              .foregroundStyle(.tint)
            Text("Transcribing")
              .font(.subheadline)
              .fontWeight(.medium)
              .foregroundStyle(.primary)
          }
          Spacer()
          HStack(spacing: 4) {
            ProgressView().scaleEffect(0.7)
            Text("\(count)")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
      }
      .buttonStyle(.plain)
    }
  }
}
