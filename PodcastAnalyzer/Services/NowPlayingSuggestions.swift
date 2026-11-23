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
            return identifiers.compactMap { id in playable.first { $0.id == id } }.map(PodcastEpisodeEntity.init)
        }

        @MainActor
        func entities(matching string: String) async throws -> [PodcastEpisodeEntity] {
            PodcastEpisodeEntity.playableEpisodes()
                .filter { $0.title.localizedStandardContains(string) || $0.podcastTitle.localizedStandardContains(string) }
                .map(PodcastEpisodeEntity.init)
        }
    }
}

extension PodcastEpisodeEntity {
    @MainActor
    init(_ episode: PlaybackEpisode) {
        id = episode.id
        imageURL = episode.imageURL
        title = episode.title
        showName = episode.podcastTitle
        // ponytail: one fetch of the subscription list per episode; fine for the ten donated.
        show = AppIntentsModelStore.subscribedPodcasts { $0.title == episode.podcastTitle }.first
        releaseDate = episode.pubDate
        duration = episode.duration.map(Double.init)
    }

    /// Only episodes DoDo already knows how to play: the current one and Up Next.
    @MainActor
    static func playableEpisodes() -> [PlaybackEpisode] {
        let manager = AudioManager.shared
        // A tap can launch DoDo in the background, before any view restored the queue.
        manager.restoreLastEpisode()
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
    /// ponytail: unordered tasks, so two quick changes can land out of order
    /// until the next change; chain the tasks if stale tiles show up.
    func donateUpNextSuggestions() {
        let entities = upNextEpisodes.prefix(10).map(PodcastEpisodeEntity.init)
        Task { try? await RelevantEntities.shared.updateEntities(entities, for: .audio(.nowPlaying)) }
    }
}
