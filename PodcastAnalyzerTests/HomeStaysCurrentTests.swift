//
//  HomeStaysCurrentTests.swift
//  PodcastAnalyzerTests
//
//  Home follows changes made on it and elsewhere in the app: stars, played
//  marks, unfollowed shows and the region chosen in Settings. Nested in the
//  serialized player suite: reloading Up Next reads the shared player.
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

extension PlayerInteractionFlowTests {

@MainActor
@Suite("Home stays current")
struct HomeStaysCurrent {

    /// See HomeUpNextSeed: a model can outlive its test while a chart loads.
    private static var retainedStores: [ModelContainer] = []

    private static let show = "Home Current Show"

    @MainActor private final class Counter { var count = 0 }

    /// Home over a store with one followed show of two unplayed episodes.
    private func loadedHome() async throws -> (home: HomeViewModel, context: ModelContext, show: PodcastInfoModel) {
        let schema = Schema([
            PodcastInfoModel.self, PodcastEpisodeModel.self, EpisodeDownloadModel.self, QueueItemModel.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        Self.retainedStores.append(container)
        let context = container.mainContext
        let show = context.insertPodcast(PodcastInfo(
            title: Self.show, description: nil,
            episodes: ["One", "Two"].map {
                PodcastEpisodeInfo(title: $0, pubDate: .now, audioURL: "https://example.com/\($0).mp3", duration: 1800)
            },
            rssUrl: "https://example.com/home-current.xml", imageURL: "", language: "en"))
        try context.save()

        let home = HomeViewModel()
        home.setModelContext(context)
        try await wait { home.hasLoadedUpNext }
        try #require(row("One", in: home) != nil)
        return (home, context, show)
    }

    private func wait(for condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func row(_ title: String, in home: HomeViewModel) -> LibraryEpisode? {
        home.upNextEpisodes.first { $0.podcastTitle == Self.show && $0.episodeInfo.title == title }
    }

    private func stored(_ title: String, in context: ModelContext) throws -> EpisodeDownloadModel? {
        let key = EpisodeKeyUtils.makeKey(podcastTitle: Self.show, episodeTitle: title)
        return try context.fetch(FetchDescriptor<EpisodeDownloadModel>(predicate: #Predicate { $0.id == key })).first
    }

    /// Posts made while `body` runs. `body` can't suspend, so no other test's
    /// post is counted.
    private func completionPosts(during body: () throws -> Void) rethrows -> Int {
        let counter = Counter()
        let token = NotificationCenter.default.addObserver(
            forName: .episodeCompletionChanged, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { counter.count += 1 } }
        defer { NotificationCenter.default.removeObserver(token) }
        try body()
        return counter.count
    }

    @Test("Marking an episode with no row played stamps it for sync, posts once and leaves Up Next")
    func markPlayedWithoutRow() async throws {
        let (home, context, _) = try await loadedHome()
        let episode = try #require(row("One", in: home))
        #expect(try stored("One", in: context) == nil)

        let posts = completionPosts { home.togglePlayed(for: episode) }

        #expect(posts == 1)
        let model = try #require(try stored("One", in: context))
        #expect(model.isCompleted)
        #expect(model.progressUpdatedAt != nil, "without the stamp an older remote row wins the next merge")
        try await wait { row("One", in: home) == nil }
        #expect(row("One", in: home) == nil)
        #expect(row("Two", in: home) != nil)
    }

    @Test("The row shows a new star, and a second tap takes it off again")
    func starTwice() async throws {
        let (home, context, _) = try await loadedHome()

        home.toggleStar(for: try #require(row("One", in: home)))
        try await wait { row("One", in: home)?.isStarred == true }
        #expect(row("One", in: home)?.isStarred == true)

        home.toggleStar(for: try #require(row("One", in: home)))
        try await wait { row("One", in: home)?.isStarred == false }
        #expect(row("One", in: home)?.isStarred == false)
        #expect(try stored("One", in: context)?.isStarred == false)
    }

    @Test("A star changes the row's equality, or SwiftUI keeps drawing the old one")
    func starBreaksEquality() async throws {
        let (home, _, _) = try await loadedHome()
        let before = try #require(row("One", in: home))
        home.toggleStar(for: before)
        try await wait { row("One", in: home)?.isStarred == true }
        #expect(row("One", in: home) != before)
    }

    @Test("A show unfollowed elsewhere is gone from Up Next when Home returns")
    func unfollow() async throws {
        let (home, context, show) = try await loadedHome()
        #expect(home.followedTitles.contains(Self.show))

        show.isSubscribed = false
        try context.save()
        home.setModelContext(context)

        #expect(!home.followedTitles.contains(Self.show))
        try await wait { row("One", in: home) == nil }
        #expect(home.upNextEpisodes.allSatisfy { $0.podcastTitle != Self.show })
    }

    @Test("Unticking the region Home shows moves Home to one still ticked")
    func untickedRegion() async throws {
        let regions = DiscoveryRegions.shared
        let (enabled, selected) = (regions.enabled, regions.selected)
        defer {
            regions.setEnabled(enabled)
            regions.select(selected)
        }
        regions.setEnabled(["us", "jp"])
        regions.select("us")
        let (home, _, _) = try await loadedHome()
        #expect(home.selectedRegion == "us")

        regions.setEnabled(["jp"])

        try await wait { home.selectedRegion == "jp" }
        #expect(home.selectedRegion == "jp")
    }

    @Test("A short episode's last seconds finish it once")
    func shortEpisodeFinishesOnce() throws {
        let schema = Schema([EpisodeDownloadModel.self, QueueItemModel.self, PlaybackProgressModel.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        Self.retainedStores.append(container)
        let previous = PlaybackStateCoordinator.shared
        defer { PlaybackStateCoordinator.shared = previous }
        let coordinator = PlaybackStateCoordinator(modelContext: container.mainContext)

        // 95 s of 120 s: within 30 s of the end, but before 90%.
        let posts = completionPosts {
            for position in [95.0, 100, 105] {
                coordinator.savePlaybackPosition(update: PlaybackPositionUpdate(
                    episodeTitle: "Short", podcastTitle: Self.show, position: position, duration: 120,
                    audioURL: "https://example.com/short.mp3", forceSync: false))
            }
        }

        #expect(posts == 1)
        #expect(try stored("Short", in: container.mainContext)?.playCount == 1)
    }
}

}
