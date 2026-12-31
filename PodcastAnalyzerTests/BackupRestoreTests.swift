//
//  BackupRestoreTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import SwiftData
import Testing

@testable import PodcastAnalyzer

@MainActor
@Suite("Backup restore")
struct BackupRestoreTests {

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            PodcastInfoModel.self, PodcastEpisodeModel.self, QueueItemModel.self, EpisodeAIAnalysis.self,
        ])
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    }

    private func makeShow(in context: ModelContext) -> PodcastInfoModel {
        let model = PodcastInfoModel(
            podcastInfo: PodcastInfo(
                title: "Show", description: nil, episodes: [], rssUrl: "https://example.com/feed",
                imageURL: "", language: "en"),
            lastUpdated: .now)
        context.insert(model)
        return model
    }

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try JSONDecoder().decode(T.self, from: try JSONEncoder().encode(value))
    }

    @Test("Every per-show setting survives a backup and restore")
    func perShowSettingsRoundTrip() throws {
        let source = try makeContainer()
        let old = makeShow(in: source.mainContext)
        old.autoTranscribeNewEpisodes = true
        old.autoDownloadPolicyRaw = "latest:3"
        old.episodeFilterInclude = "a"
        old.episodeFilterExclude = "b"
        old.episodeFilterMinDuration = 60
        old.playbackSpeedOverride = 1.5
        old.skipIntroSeconds = 30
        old.skipOutroSeconds = 15
        old.skipsMusic = true
        old.autoAddToQueueSetting = AutoAddToQueueSetting.top.rawValue
        old.notifyNewEpisodes = false
        old.episodesOldestFirst = true
        old.hostNames = ["Ann"]
        old.transcriptionTerms = ["SwiftData"]
        old.watchEpisodeCount = 3

        let target = try makeContainer()
        let new = makeShow(in: target.mainContext)
        var warnings: [String] = []
        BackupService.shared.applyPodcastSettings(
            try roundTrip(BackupPodcast(from: old)), in: target.mainContext, warnings: &warnings)

        #expect(warnings.isEmpty)
        #expect(new.autoTranscribeNewEpisodes)
        #expect(new.autoDownloadPolicyRaw == "latest:3")
        #expect(new.episodeFilterInclude == "a")
        #expect(new.episodeFilterExclude == "b")
        #expect(new.episodeFilterMinDuration == 60)
        #expect(new.playbackSpeedOverride == 1.5)
        #expect(new.skipIntroSeconds == 30)
        #expect(new.skipOutroSeconds == 15)
        #expect(new.skipsMusic)
        #expect(new.autoAddToQueueSetting == AutoAddToQueueSetting.top.rawValue)
        #expect(!new.notifyNewEpisodes)
        #expect(new.episodesOldestFirst)
        #expect(new.hostNames == ["Ann"])
        #expect(new.transcriptionTerms == ["SwiftData"])
        #expect(new.watchEpisodeCount == 3)
    }

    @Test("A backup without the newer per-show fields still decodes and changes none of them")
    func oldBackupStillImports() throws {
        let json = """
        {"rssUrl":"https://example.com/feed","title":"Show","imageURL":"","language":"en","dateAdded":0,
         "isSubscribed":true,"autoTranscribeNewEpisodes":false,"episodeFilterInclude":"",
         "episodeFilterExclude":"","episodeFilterMinDuration":0}
        """
        let backup = try JSONDecoder().decode(BackupPodcast.self, from: Data(json.utf8))

        let container = try makeContainer()
        let show = makeShow(in: container.mainContext)
        show.playbackSpeedOverride = 2
        show.hostNames = ["Ann"]
        var warnings: [String] = []
        BackupService.shared.applyPodcastSettings(backup, in: container.mainContext, warnings: &warnings)

        #expect(show.playbackSpeedOverride == 2)
        #expect(show.hostNames == ["Ann"])
    }

    @Test("Restoring adds to Up Next, and the stored rows match what the player gets")
    func queueIsAppended() throws {
        let container = try makeContainer()
        let context = container.mainContext
        func episode(_ id: String) -> PlaybackEpisode {
            PlaybackEpisode(id: id, title: id, podcastTitle: "Show", audioURL: "u", imageURL: nil)
        }
        context.insert(QueueItemModel(from: episode("a"), position: 0))
        let backup = ["c", "a", "playing", "b"].enumerated().map { position, id in
            BackupQueueItem(position: position, id: id, episodeTitle: id, podcastTitle: "Show", audioURL: "u")
        }

        var summary = BackupService.ImportSummary()
        let queue = BackupService.shared.appendQueue(
            backup, to: [episode("a")], playingID: "playing", limit: 3, in: context, summary: &summary)
        try context.save()

        let stored = try context.fetch(FetchDescriptor<QueueItemModel>(sortBy: [SortDescriptor(\.position)]))
        #expect(queue.map(\.id) == ["a", "c", "b"])
        #expect(stored.map(\.id) == queue.map(\.id))
        #expect(summary.queueAdded == 2)
    }

    @Test("The raw model output of an analysis is restored")
    func rawResponseRoundTrips() throws {
        let analysis = EpisodeAIAnalysis(episodeAudioURL: "u", episodeTitle: "E", podcastTitle: "Show")
        analysis.rawResponse = "not json"

        let container = try makeContainer()
        var summary = BackupService.ImportSummary()
        BackupService.shared.upsertAIAnalysis(
            try roundTrip(BackupAIAnalysis(from: analysis)), in: container.mainContext, summary: &summary)

        let restored = try container.mainContext.fetch(FetchDescriptor<EpisodeAIAnalysis>())
        #expect(restored.first?.rawResponse == "not json")
    }
}
