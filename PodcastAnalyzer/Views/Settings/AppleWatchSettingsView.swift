//
//  AppleWatchSettingsView.swift
//  PodcastAnalyzer
//
//  What DoDo puts on the Apple Watch, in the layout of the Watch app's own
//  Podcasts page. The system Watch app only hosts static settings bundles, and
//  this screen needs the user's shows, so it lives here instead.
//

#if os(iOS)

import SwiftData
import SwiftUI

struct AppleWatchSettingsView: View {
  @Environment(\.modelContext) private var modelContext
  @AppStorage(WatchLibraryBuilder.Keys.upNextCount) private var upNextCount = 0
  @AppStorage(WatchLibraryBuilder.Keys.includesSaved) private var includesSaved = false
  @State private var session = PhoneWatchSession.shared

  @Query(
    filter: #Predicate<PodcastInfoModel> { $0.isSubscribed && $0.watchEpisodeCount > 0 },
    sort: \PodcastInfoModel.title)
  private var watchShows: [PodcastInfoModel]

  private var targets: [PlaybackEpisode] { session.library.downloads }
  private var downloadedCount: Int {
    targets.count { session.watchDownloadedIDs.contains(WatchLibraryBuilder.key($0)) }
  }

  var body: some View {
    List {
      if !session.isWatchAppInstalled {
        ContentUnavailableView(
          "DoDo Isn't on Your Watch",
          systemImage: "applewatch.slash",
          description: Text("Install it from the Watch app on this iPhone, then choose what to keep on your wrist.")
        )
      }

      Section {
        VStack(spacing: 6) {
          Text("^[\(targets.count) Episode](inflect: true)")
            .font(.title3.bold())
          Text("Your watch usually fetches these while it's charging.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
          ProgressView(value: Double(downloadedCount), total: Double(max(targets.count, 1)))
            .tint(.orange)
            .padding(.top, 6)
            .accessibilityLabel(Text("\(downloadedCount) of \(targets.count) downloaded"))
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
      } footer: {
        Text("Finished episodes clear off the watch on their own, to free up space.")
      }

      Section {
        Picker(selection: $upNextCount) {
          ForEach(WatchLibrarySnapshot.episodeCountChoices, id: \.self) { count in
            countLabel(count).tag(count)
          }
        } label: {
          Label("Up Next", systemImage: "play.square.stack")
        }
        Toggle(isOn: $includesSaved) {
          Label("Saved", systemImage: "bookmark")
        }
      } header: {
        Text("From Your Lists")
      } footer: {
        Text("Episodes from these lists download to your watch automatically.")
      }

      Section {
        NavigationLink {
          AddWatchShowsView()
        } label: {
          Label("Choose Shows…", systemImage: "plus")
        }
        ForEach(watchShows) { podcast in
          WatchShowRow(podcast: podcast)
        }
        .onDelete { offsets in
          for index in offsets { watchShows[index].watchEpisodeCount = 0 }
          modelContext.saveOrLog()
          session.refreshLibrary()
        }
      } header: {
        Text("Shows")
      } footer: {
        Text("Each show here downloads its newest unplayed episodes to your watch automatically.")
      }
    }
    .navigationTitle("Apple Watch")
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: upNextCount) { session.refreshLibrary() }
    .onChange(of: includesSaved) { session.refreshLibrary() }
    .onAppear { session.refreshLibrary() }
  }
}

private func countLabel(_ count: Int) -> Text {
  count == 0 ? Text("Off") : Text("^[\(count) Episode](inflect: true)")
}

private struct WatchShowRow: View {
  @Bindable var podcast: PodcastInfoModel
  @Environment(\.modelContext) private var modelContext
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// Laid out by hand rather than as the picker's label: a menu picker moves
  /// its value under the label once the label runs long, so a long show title
  /// pushed the count onto its own line. At accessibility text sizes the count
  /// alone is wide enough to squeeze the title to a word, so it stacks instead.
  var body: some View {
    let stacked = dynamicTypeSize.isAccessibilitySize
    let layout = stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 12))
    layout {
      HStack(spacing: 12) {
        CachedArtworkImage(urlString: podcast.imageURL, size: 36, cornerRadius: 6)
        Text(podcast.title)
          .lineLimit(stacked ? nil : 2)
          // The picker below carries the title as its label, so VoiceOver
          // reads the row once: show name, then count.
          .accessibilityHidden(true)
      }
      if !stacked {
        Spacer(minLength: 8)
      }
      Picker(podcast.title, selection: $podcast.watchEpisodeCount) {
        ForEach(WatchLibrarySnapshot.episodeCountChoices, id: \.self) { count in
          countLabel(count).tag(count)
        }
      }
      .labelsHidden()
      .pickerStyle(.menu)
      .fixedSize()
    }
    .onChange(of: podcast.watchEpisodeCount) {
      modelContext.saveOrLog()
      PhoneWatchSession.shared.refreshLibrary()
    }
  }
}

/// Subscribed shows not yet on the watch. Tapping one sends its newest episode.
private struct AddWatchShowsView: View {
  @Environment(\.modelContext) private var modelContext
  @Query(
    filter: #Predicate<PodcastInfoModel> { $0.isSubscribed && $0.watchEpisodeCount == 0 },
    sort: \PodcastInfoModel.title)
  private var podcasts: [PodcastInfoModel]

  var body: some View {
    List {
      if podcasts.isEmpty {
        ContentUnavailableView(
          "All Shows Added",
          systemImage: "checkmark.circle",
          description: Text("Every show you subscribe to is already on your watch.")
        )
      } else {
        Section {
          ForEach(podcasts) { podcast in
            Button {
              podcast.watchEpisodeCount = 1
              modelContext.saveOrLog()
              PhoneWatchSession.shared.refreshLibrary()
            } label: {
              HStack(spacing: 12) {
                CachedArtworkImage(urlString: podcast.imageURL, size: 36, cornerRadius: 6)
                Text(podcast.title)
                  .lineLimit(2)
                  .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "plus.circle")
                  .foregroundStyle(.tint)
              }
            }
          }
        } footer: {
          Text("Tap a show and its newest episode downloads to your watch automatically. Change how many on the Apple Watch page.")
        }
      }
    }
    .navigationTitle("Choose Shows")
    .navigationBarTitleDisplayMode(.inline)
  }
}

private enum AppleWatchSettingsPreviewData {
  /// Two shows already on the watch, one with a title long enough to wrap, and
  /// one left for Choose Shows. Previews have no paired watch, so the page
  /// also shows its "isn't on your watch" card, as it would for real.
  static let shows: [PodcastInfoModel] = [
    ("Signal & Noise", 1),
    ("The Morning Commute Briefing With a Show Title Long Enough to Wrap", 2),
    ("Nobody Reads the Docs", 0),
  ].enumerated().map { index, show in
    let podcast = PodcastInfoModel(
      podcastInfo: PodcastInfo(
        title: show.0, description: nil, episodes: [],
        rssUrl: "https://example.com/feed\(index).xml", imageURL: "", language: "en"),
      lastUpdated: .now)
    podcast.watchEpisodeCount = show.1
    return podcast
  }

  static let container: ModelContainer = {
    do {
      let container = try ModelContainer(
        for: PodcastInfoModel.self, EpisodeDownloadModel.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true)
      )
      shows.forEach(container.mainContext.insert)
      return container
    } catch {
      fatalError("Preview container failed to build: \(error)")
    }
  }()
}

#Preview("Apple Watch settings") {
  NavigationStack {
    AppleWatchSettingsView()
  }
  .modelContainer(AppleWatchSettingsPreviewData.container)
}

/// What the hand-built row exists for. Flip the canvas's Dynamic Type variants:
/// up to XXX Large the count stays on the title's line; at the accessibility
/// sizes the row stacks so the long title is never cut to a word.
#Preview("Show rows") {
  List(AppleWatchSettingsPreviewData.shows.filter { $0.watchEpisodeCount > 0 }) { podcast in
    WatchShowRow(podcast: podcast)
  }
  .modelContainer(AppleWatchSettingsPreviewData.container)
}

#endif
