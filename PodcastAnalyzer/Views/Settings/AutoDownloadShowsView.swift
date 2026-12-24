//
//  AutoDownloadShowsView.swift
//  PodcastAnalyzer
//
//  Every subscribed show's auto-download policy on one screen, instead of
//  opening each show's settings. Same field the show settings sheet writes.
//

import SwiftData
import SwiftUI

struct AutoDownloadShowsView: View {
  @Environment(\.modelContext) private var modelContext

  // Only denormalized fields (title, imageURL, autoDownloadPolicyRaw) are read,
  // so the podcastInfo episode blob is never decoded.
  @Query(filter: #Predicate<PodcastInfoModel> { $0.isSubscribed }, sort: \PodcastInfoModel.title)
  private var podcasts: [PodcastInfoModel]

  var body: some View {
    List {
      if podcasts.isEmpty {
        ContentUnavailableView(
          "No Subscriptions",
          systemImage: "square.stack",
          description: Text("Shows you follow appear here.")
        )
      } else {
        Section {
          ForEach(podcasts) { podcast in
            AutoDownloadShowRow(podcast: podcast)
          }
        }
      }
    }
    .navigationTitle("Auto Download")
    .platformToolbarTitleDisplayMode()
    .toolbar {
      if !podcasts.isEmpty {
        Menu("Set All") {
          ForEach([AutoDownloadPolicy.useDefault] + AutoDownloadPolicy.choices, id: \.self) { policy in
            Button(policy.displayName) { setAll(policy) }
          }
        }
      }
    }
  }

  private func setAll(_ policy: AutoDownloadPolicy) {
    for podcast in podcasts {
      podcast.autoDownloadPolicyRaw = policy.rawValue
    }
    modelContext.saveOrLog()
    DownloadManager.shared.pruneAutoDownloads()
    Task { await AutoDownloadCoordinator.shared.backfillAll() }
  }
}

private struct AutoDownloadShowRow: View {
  let podcast: PodcastInfoModel
  @Environment(\.modelContext) private var modelContext

  /// Applies a pick made on this row. An `onChange` would also run for every
  /// row "Set All" touches, which already prunes and backfills once for all.
  private var policy: Binding<String> {
    Binding {
      podcast.autoDownloadPolicyRaw
    } set: { raw in
      podcast.autoDownloadPolicyRaw = raw
      modelContext.saveOrLog()
      DownloadManager.shared.pruneAutoDownloads()
      let title = podcast.title
      Task { await AutoDownloadCoordinator.shared.backfill(podcastTitle: title) }
    }
  }

  var body: some View {
    Picker(selection: policy) {
      ForEach([AutoDownloadPolicy.useDefault] + AutoDownloadPolicy.choices, id: \.self) { policy in
        Text(policy.displayName).tag(policy.rawValue)
      }
    } label: {
      HStack(spacing: 12) {
        CachedArtworkImage(urlString: podcast.imageURL, size: 36, cornerRadius: 6)
        Text(podcast.title)
          .lineLimit(2)
      }
    }
    #if os(iOS)
    .pickerStyle(.menu)
    #endif
  }
}
