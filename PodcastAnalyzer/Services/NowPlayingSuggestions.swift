//
//  NowPlayingSuggestions.swift
//  PodcastAnalyzer
//
//  The tiles Now Playing shows when nothing is playing. The system picks them
//  from entities an app donates for `.audio(.nowPlaying)`, and plays a tapped
//  one through the app's `playAudio` intent. Both must use the audio schema,
//  or the system has no way to play them.
//

import AppIntents
import Foundation
import SwiftData

@AppEntity(schema: .audio.podcastEpisode)
struct PodcastEpisodeEntity {
    static let defaultQuery = PodcastEpisodeEntityQuery()

    let id: String
    var title: String
    var showName: String?
    var show: PodcastAppEntity?
    var releaseDate: Date?
    var duration: Double?
    var imageURL: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: showName.map { "\($0)" },
            image: imageURL.flatMap(URL.init(string:)).map { .init(url: $0) }
        )
    }

    struct PodcastEpisodeEntityQuery: EntityStringQuery {
        @MainActor
        func entities(for identifiers: [String]) async throws -> [PodcastEpisodeEntity] {
            let playable = PodcastEpisodeEntity.playableEpisodes()
            return PodcastEpisodeEntity.entities(identifiers.compactMap { id in
                playable.first { $0.id == id } ?? PodcastEpisodeEntity.storedEpisode(id: id)
            })
        }

        @MainActor
        func entities(matching string: String) async throws -> [PodcastEpisodeEntity] {
            PodcastEpisodeEntity.entities(
                PodcastEpisodeEntity.playableEpisodes()
                    .filter { $0.title.localizedStandardContains(string) || $0.podcastTitle.localizedStandardContains(string) })
        }
    }
}

extension PodcastEpisodeEntity {
    init(_ episode: PlaybackEpisode, show: PodcastAppEntity? = nil) {
        id = episode.id
        imageURL = episode.imageURL
        title = episode.title
        showName = episode.podcastTitle
        self.show = show
        releaseDate = episode.pubDate
        duration = episode.duration.map(Double.init)
    }

    /// One fetch of the subscriptions for the whole batch.
    @MainActor
    static func entities(_ episodes: [PlaybackEpisode]) -> [PodcastEpisodeEntity] {
        let titles = Set(episodes.map(\.podcastTitle))
        let shows = Dictionary(
            AppIntentsModelStore.subscribedPodcasts { titles.contains($0.title) }.map { ($0.title, $0) },
            uniquingKeysWith: { first, _ in first })
        return episodes.map { PodcastEpisodeEntity($0, show: shows[$0.podcastTitle]) }
    }

    /// An episode of a stored show, found by its composite id, so "this
    /// episode" on a detail page resolves even when it isn't queued. Decodes
    /// that one show's episodes.
    @MainActor
    static func storedEpisode(id: String) -> PlaybackEpisode? {
        guard let key = EpisodeKeyUtils.parseKey(id),
              let context = AppIntentsModelStore.container?.mainContext else { return nil }
        let podcastTitle = key.podcastTitle
        let shows = (try? context.fetch(FetchDescriptor<PodcastInfoModel>(
            predicate: #Predicate { $0.title == podcastTitle }))) ?? []
        for show in shows {
            let info = show.podcastInfo
            guard let episode = info.episodes.first(where: { $0.title == key.episodeTitle }),
                  let audioURL = episode.audioURL, !audioURL.isEmpty else { continue }
            return PlaybackEpisode(
                id: id, title: episode.title, podcastTitle: show.title, audioURL: audioURL,
                imageURL: episode.imageURL ?? info.imageURL,
                episodeDescription: episode.podcastEpisodeDescription,
                pubDate: episode.pubDate, duration: episode.duration, guid: episode.guid)
        }
        return nil
    }

    /// Only episodes DoDo already knows how to play: the current one and Up Next.
    @MainActor
    static func playableEpisodes() -> [PlaybackEpisode] {
        let manager = AudioManager.shared
        return [manager.currentEpisode].compactMap(\.self) + manager.upNextEpisodes
    }
}

@UnionValue
enum AudioItem {
    case podcastEpisode(PodcastEpisodeEntity)
}

@AppEnum(schema: .audio.playbackAttributes)
enum PlaybackAttributes: String {
    case shuffle
    case `repeat`

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .shuffle: "Shuffle",
        .repeat: "Repeat",
    ]
}

@AppEnum(schema: .audio.queueInsertionLocation)
enum QueueInsertionLocation: String {
    case next
    case tail

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .next: "Play Next",
        .tail: "Play Last",
    ]
}

/// The schema requires it; DoDo has no warm-up step, so none ever resolves.
@AppEntity(schema: .audio.warmupAudioQueueResult)
struct WarmupAudioQueueResult {
    static let defaultQuery = WarmupAudioQueueResultQuery()

    let id: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }

    struct WarmupAudioQueueResultQuery: EntityStringQuery {
        func entities(for identifiers: [String]) async throws -> [WarmupAudioQueueResult] { [] }
        func entities(matching string: String) async throws -> [WarmupAudioQueueResult] { [] }
    }
}

@AppIntent(schema: .audio.playAudio)
struct PlayEpisodeIntent {
    var audioEntity: AudioItem
    var playbackAttributes: Set<PlaybackAttributes>
    var warmupAudioQueueResult: WarmupAudioQueueResult?
    var queueLocation: QueueInsertionLocation?

    @MainActor
    func perform() async throws -> some IntentResult {
        guard case .podcastEpisode(let entity) = audioEntity,
              let episode = PodcastEpisodeEntity.playableEpisodes().first(where: { $0.id == entity.id })
                ?? PodcastEpisodeEntity.storedEpisode(id: entity.id)
        else { return .result() }
        let manager = AudioManager.shared
        switch queueLocation {
        case .next:
            _ = manager.playNext(episode)
        case .tail:
            _ = manager.addToQueue(episode)
        case nil:
            // play(episode:) toggles pause when handed the episode that is already playing.
            guard !(manager.currentEpisode?.id == episode.id && manager.isPlaying) else { break }
            let start = PlaybackStateCoordinator.savedPlaybackPosition(
                podcastTitle: episode.podcastTitle, episodeTitle: episode.title)
            manager.play(
                episode: episode, audioURL: episode.audioURL, startTime: start,
                imageURL: episode.imageURL, useDefaultSpeed: start == 0)
        }
        return .result()
    }
}

extension AudioManager {
    /// Up Next changes in bursts (Home reseeding, an episode ending), so an
    /// unchanged list is skipped, and each donation waits for the one before
    /// it: an older set must never land last.
    func donateUpNextSuggestions() {
        let episodes = Array(upNextEpisodes.prefix(10))
        let ids = episodes.map(\.id)
        guard ids != SuggestionDonation.lastIDs else { return }
        SuggestionDonation.lastIDs = ids
        let entities = PodcastEpisodeEntity.entities(episodes)
        let previous = SuggestionDonation.task
        SuggestionDonation.task = Task {
            await previous?.value
            try? await RelevantEntities.shared.updateEntities(entities, for: .audio(.nowPlaying))
        }
    }
}

@MainActor
private enum SuggestionDonation {
    static var lastIDs: [String]?
    static var task: Task<Void, Never>?
}

extension EntityIdentifier {
    /// What an episode page is showing, so Siri and Apple Intelligence can
    /// act on "this episode".
    static func episode(podcastTitle: String, episodeTitle: String) -> EntityIdentifier {
        EntityIdentifier(
            for: PodcastEpisodeEntity.self,
            identifier: EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle))
    }
}
