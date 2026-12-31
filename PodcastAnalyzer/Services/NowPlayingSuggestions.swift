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
import MediaIntents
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
            PodcastEpisodeEntity.entities(PodcastEpisodeEntity.search(string))
        }
    }
}

/// How Siri finds the episode someone asks for by name.
extension PodcastEpisodeEntity.PodcastEpisodeEntityQuery: IntentValueQuery {
    @MainActor
    func values(for search: AudioSearch) async throws -> [PodcastEpisodeEntity] {
        switch search.criteria {
        case .searchQuery(let query): PodcastEpisodeEntity.entities(PodcastEpisodeEntity.search(query))
        case .unspecified: PodcastEpisodeEntity.entities(PodcastEpisodeEntity.playableEpisodes())
        case .url: []
        @unknown default: []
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
    /// episode" on a detail page resolves even when it isn't queued.
    @MainActor
    static func storedEpisode(id: String) -> PlaybackEpisode? {
        guard let key = EpisodeKeyUtils.parseKey(id),
              let context = AppIntentsModelStore.container?.mainContext else { return nil }
        let podcastTitle = key.podcastTitle
        let shows = (try? context.fetch(FetchDescriptor<PodcastInfoModel>(
            predicate: #Predicate { $0.title == podcastTitle }))) ?? []
        for show in shows {
            guard let episode = show.episode(titled: key.episodeTitle),
                  let audioURL = episode.audioURL, !audioURL.isEmpty else { continue }
            return playback(episode, audioURL: audioURL, show: show)
        }
        return nil
    }

    private static func playback(
        _ episode: PodcastEpisodeInfo, audioURL: String, show: PodcastInfoModel
    ) -> PlaybackEpisode {
        PlaybackEpisode(
            id: EpisodeKeyUtils.makeKey(podcastTitle: show.title, episodeTitle: episode.title),
            title: episode.title, podcastTitle: show.title, audioURL: audioURL,
            imageURL: episode.imageURL ?? show.imageURL,
            episodeDescription: episode.podcastEpisodeDescription,
            pubDate: episode.pubDate, duration: episode.duration, guid: episode.guid)
    }

    /// A whole word of the show's title: "AI" doesn't name "Daily Tech".
    /// Chinese doesn't mark its words, so there any part will do.
    nonisolated static func names(_ word: String, showTitled title: String) -> Bool {
        guard title.localizedStandardContains(word) else { return false }
        return CJKTextUtils.containsCJK(word)
            || title.split { !$0.isLetter && !$0.isNumber }.contains { $0.localizedStandardCompare(word) == .orderedSame }
    }

    /// Queued episodes with that title, then episodes of the subscribed shows,
    /// newest first. Every word has to be in
    /// the episode's or the show's title. A show named with nothing that
    /// matches, as in "the latest <show>", gives its latest episodes.
    @MainActor
    static func search(_ query: String) -> [PlaybackEpisode] {
        guard let context = AppIntentsModelStore.container?.mainContext else { return [] }
        let shows = (try? context.fetch(FetchDescriptor<PodcastInfoModel>(
            predicate: #Predicate { $0.isSubscribed }))) ?? []
        var matches: [PlaybackEpisode] = []
        var latest: [PlaybackEpisode] = []
        for show in shows where !show.title.isEmpty {
            // Chinese has no spaces to split on, so the show's name is cut out first.
            let rest = query.replacingOccurrences(
                of: show.title, with: " ", options: [.caseInsensitive, .diacriticInsensitive])
            let words = rest.split(whereSeparator: \.isWhitespace).map(String.init)
                .filter { !names($0, showTitled: show.title) }
            let playable = { (episodes: [PodcastEpisodeInfo]) in
                episodes.compactMap { episode in
                    episode.audioURL.flatMap { $0.isEmpty ? nil : playback(episode, audioURL: $0, show: show) }
                }
            }
            if let word = words.max(by: { $0.count < $1.count }) {
                matches += playable(show.episodes(matching: word)).filter { episode in
                    words.allSatisfy(episode.title.localizedStandardContains)
                }
            }
            if words.isEmpty || rest != query { latest += playable(show.latestEpisodes(3)) }
        }
        let queued = playableEpisodes().filter { $0.title.localizedStandardContains(query) }
        let queuedIDs = Set(queued.map(\.id))
        let found = (matches.isEmpty && queued.isEmpty ? latest : matches)
            .filter { !queuedIDs.contains($0.id) }
            .sorted { ($0.pubDate ?? .distantPast) > ($1.pubDate ?? .distantPast) }
        return queued + found.prefix(20)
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
            manager.ensurePlaying(episode)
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
