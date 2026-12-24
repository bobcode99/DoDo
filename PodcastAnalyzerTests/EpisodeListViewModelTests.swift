//
//  EpisodeListViewModelTests.swift
//  PodcastAnalyzerTests
//
//  A show's episode list: what survives leaving and coming back, what the
//  header's play button picks, and what the filter chips show.
//

import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Show page episode list")
struct EpisodeListViewModelTests {

    private let showTitle = "List Show \(UUID().uuidString)"

    /// Newest first, a day apart.
    private func makeShow(_ titles: [String], in context: ModelContext) -> PodcastInfoModel {
        let episodes = titles.enumerated().map { index, title in
            PodcastEpisodeInfo(
                title: title,
                pubDate: Date(timeIntervalSince1970: 1_770_000_000 - Double(index) * 86_400),
                audioURL: "https://example.com/\(title).mp3",
                duration: 1800)
        }
        return context.insertPodcast(PodcastInfo(
            title: showTitle, description: nil, episodes: episodes,
            rssUrl: "https://example.com/\(showTitle).xml", imageURL: "", language: "en"))
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            PodcastInfoModel.self, PodcastEpisodeModel.self, EpisodeDownloadModel.self,
            EpisodeTranscriptModel.self, EpisodeAIAnalysis.self,
        ])
        return ModelContext(try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]))
    }

    private func makeList(_ show: PodcastInfoModel, _ context: ModelContext) -> EpisodeListViewModel {
        let list = EpisodeListViewModel(podcastModel: show)
        list.setModelContext(context)
        return list
    }

    @discardableResult
    private func record(
        _ title: String, position: TimeInterval = 0, playedAt: Date? = nil, completed: Bool = false,
        in context: ModelContext
    ) -> EpisodeDownloadModel {
        let model = EpisodeDownloadModel(
            episodeTitle: title, podcastTitle: showTitle, audioURL: "https://example.com/\(title).mp3",
            lastPlaybackPosition: position, duration: 1800, isCompleted: completed, lastPlayedDate: playedAt)
        context.insert(model)
        return model
    }

    private func records(in context: ModelContext) throws -> [EpisodeDownloadModel] {
        try context.fetch(FetchDescriptor<EpisodeDownloadModel>())
    }

    // MARK: - Leaving and coming back

    @Test("Starring an episode another page already stored reuses its record")
    func starReusesRecordStoredElsewhere() throws {
        let context = try makeContext()
        let list = makeList(makeShow(["A"], in: context), context)
        record("A", position: 600, in: context)
        try context.save()

        list.toggleStar(for: list.podcastInfo.episodes[0])

        let stored = try records(in: context)
        #expect(stored.count == 1)
        #expect(stored.first?.isStarred == true)
        #expect(stored.first?.lastPlaybackPosition == 600)
    }

    @Test("Coming back shows what changed on the pushed page, and keeps the filter")
    func resumePicksUpChanges() throws {
        let context = try makeContext()
        let list = makeList(makeShow(["A", "B"], in: context), context)
        list.selectedFilter = .starred
        list.cleanup()
        record("B", in: context).isStarred = true
        try context.save()

        list.resume()

        #expect(list.selectedFilter == .starred)
        #expect(list.filteredEpisodes.map(\.title) == ["B"])
    }

    @Test("Downloads are followed again after coming back")
    func resumeFollowsDownloads() async throws {
        let context = try makeContext()
        let list = makeList(makeShow(["A"], in: context), context)
        let key = list.makeEpisodeKey(list.podcastInfo.episodes[0])
        defer { DownloadManager.shared.downloadStates[key] = nil }
        list.cleanup()
        list.resume()

        DownloadManager.shared.downloadStates[key] = .failed(error: "test")

        #expect(await eventually { list.downloadStatesSnapshot[key] == .failed(error: "test") })
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}
