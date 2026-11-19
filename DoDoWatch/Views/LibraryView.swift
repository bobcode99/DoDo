import CloudKit
import SwiftData
import SwiftUI

struct LibraryView: View {
  @Query(sort: \SubscribedPodcastModel.latestEpisodeDate, order: .reverse)
  private var subscriptions: [SubscribedPodcastModel]

  @State private var accountIssue: String?

  var body: some View {
    List {
      Section {
        NavigationLink(value: WatchRoute.saved) {
          MenuLabel("Saved", systemImage: "bookmark")
        }
        NavigationLink(value: WatchRoute.downloads) {
          MenuLabel("Downloaded", systemImage: "arrow.down.circle")
        }
      }

      Section("Shows") {
        if subscriptions.isEmpty {
          ContentUnavailableView(
            "No Shows",
            systemImage: "antenna.radiowaves.left.and.right.slash",
            description: Text(
              accountIssue ?? String(localized: "Subscribe on your iPhone and your shows appear here.")
            )
          )
        } else {
          ForEach(subscriptions) { podcast in
            NavigationLink(
              value: WatchRoute.show(
                WatchShow(rssUrl: podcast.rssUrl, title: podcast.title, imageURL: podcast.imageURL))
            ) {
              ShowRow(podcast: podcast)
            }
          }
        }
      }
    }
    .navigationTitle("Library")
    .toolbarTitleDisplayMode(.large)
    .nowPlayingToolbar()
    .task { accountIssue = await iCloudIssue() }
  }

  private func iCloudIssue() async -> String? {
    let container = CKContainer(identifier: DoDoWatchApp.cloudKitContainerIdentifier)
    guard let status = try? await container.accountStatus() else { return nil }
    switch status {
    case .available:
      return nil
    case .noAccount:
      return String(localized: "Sign in to iCloud on your iPhone to see your shows here.")
    case .restricted:
      return String(localized: "iCloud is restricted on this device, so shows can't sync.")
    case .couldNotDetermine, .temporarilyUnavailable:
      return String(localized: "Can't reach iCloud right now. Shows appear once it's back.")
    @unknown default:
      return nil
    }
  }
}

private struct ShowRow: View {
  let podcast: SubscribedPodcastModel

  var body: some View {
    HStack(spacing: 10) {
      WatchArtwork(urlString: podcast.imageURL, size: 40)

      VStack(alignment: .leading, spacing: 2) {
        Text(podcast.title)
          .font(.body)
          .lineLimit(2)

        if let date = podcast.latestEpisodeDate {
          Text(date, format: .relative(presentation: .named))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
    }
    .padding(.vertical, 2)
  }
}
