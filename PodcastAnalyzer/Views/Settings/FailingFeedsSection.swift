//
//  FailingFeedsSection.swift
//  PodcastAnalyzer
//
//  The followed shows whose feeds have stopped answering, in the sync settings.
//

import SwiftData
import SwiftUI

/// Shows nothing while every feed works.
struct FailingFeedsSection: View {
  @Query(
    filter: #Predicate<PodcastInfoModel> { $0.isSubscribed && $0.feedFailingSince != nil },
    sort: \PodcastInfoModel.title
  )
  private var failing: [PodcastInfoModel]

  var body: some View {
    let shows = failing.filter { $0.feedProblem != nil }
    if !shows.isEmpty {
      Section {
        ForEach(shows) { show in
          #if os(iOS)
          NavigationLink(value: PodcastBrowseRoute(podcastModel: show)) { row(show) }
          #else
          row(show)
          #endif
        }
      } header: {
        Text("Can't Update")
      } footer: {
        Text("These shows have failed to update for at least 3 days. Open a show to try again or change its feed URL.")
      }
    }
  }

  private func row(_ show: PodcastInfoModel) -> some View {
    HStack(spacing: 12) {
      CachedArtworkImage(urlString: show.imageURL, size: 36, cornerRadius: 6)
      VStack(alignment: .leading, spacing: 2) {
        Text(show.title)
          .lineLimit(2)
        if let problem = show.feedProblem {
          Text(problem.explanation)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }
}
