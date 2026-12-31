//
//  PodcastAppIntents.swift
//  PodcastAnalyzer
//
//  AppIntents for Shortcuts integration - enables Apple Intelligence via Shortcuts
//  Users can create Shortcuts that use Apple Intelligence to analyze transcripts
//

import SwiftData
import AppIntents
import Foundation
import Nuke
import SwiftUI

// MARK: - Import Podcasts Intent

/// Intent that allows Shortcuts to import podcasts from Apple Podcasts export
/// Accepts combined text with RSS URLs and subscribes to all podcasts
struct ImportPodcastsIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Podcasts from List"
    static let description = IntentDescription(
        "Import and subscribe to podcasts from an exported podcast list. Pass the combined text containing RSS feed URLs."
    )

    @Parameter(title: "Combined Text", description: "The exported podcast list containing RSS feed URLs")
    var combinedText: String

    static var parameterSummary: some ParameterSummary {
        Summary("Import podcasts from \(\.$combinedText)")
    }

    // Import lands in the app's UI, so switch to it before perform() runs.
    static var supportedModes: IntentModes { .foreground }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        // Parse the combined text to extract RSS URLs
        let rssURLs = parseRSSURLs(from: combinedText)

        if rssURLs.isEmpty {
            return .result(value: String(localized: "No RSS feed URLs found in the provided text."))
        }

        guard let container = AppIntentsModelStore.container else {
            throw PodcastIntentError.libraryUnavailable
        }

        // Importing *is* completing setup — if this ran from first-launch
        // onboarding (the "Run Shortcut" button), land on the home screen next
        // instead of returning to the guide. Mirrors the
        // podcastanalyzer://import-podcasts handler in the App struct.
        UserDefaults.standard.set(true, forKey: Constants.hasCompletedOnboardingKey)

        PodcastImportManager.shared.startImport(rssURLs, into: container)

        return .result(value: String(localized: "Importing \(rssURLs.count) podcasts. Please wait..."))
    }

    private func parseRSSURLs(from text: String) -> [String] {
        var urls: [String] = []
        let lines = text.components(separatedBy: .newlines)

        var inURLSection = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed == "__PodcastFeedURLs__" {
                inURLSection = true
                continue
            }

            if trimmed == "__PodcastNames__" {
                inURLSection = false
                continue
            }

            if inURLSection && !trimmed.isEmpty {
                // Validate it looks like a URL
                if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
                    urls.append(trimmed)
                }
            }
        }

        return urls
    }
}

// MARK: - Analyze Transcript Intent

/// Intent that allows Shortcuts to analyze podcast transcripts
/// Users can create a Shortcut with Apple Intelligence actions and connect it here
struct AnalyzeTranscriptIntent: AppIntent {
    static let title: LocalizedStringResource = "Analyze Podcast Transcript"
    static let description = IntentDescription(
        "Analyze a podcast transcript using AI. Connect this to an AI action in Shortcuts."
    )

    @Parameter(title: "Transcript Text", description: "The transcript text to analyze")
    var transcript: String

    @Parameter(title: "Episode Title", description: "The podcast episode title")
    var episodeTitle: String

    @Parameter(title: "Podcast Name", description: "The podcast name")
    var podcastName: String

    @Parameter(title: "Analysis Type", description: "Type of analysis to perform")
    var analysisType: AnalysisTypeEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Analyze \(\.$episodeTitle) transcript") {
            \.$transcript
            \.$podcastName
            \.$analysisType
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        // This intent receives the transcript and analysis type
        // It should be connected to an Apple Intelligence action in Shortcuts
        // The Shortcut will process and return the result

        let prompt = buildPrompt(for: analysisType.type, transcript: transcript, episodeTitle: episodeTitle, podcastName: podcastName)

        // Return the formatted prompt for Apple Intelligence to process
        // Users will connect this to "Ask ChatGPT/Apple Intelligence" action
        return .result(value: prompt)
    }

    private func buildPrompt(for type: ShortcutAnalysisType, transcript: String, episodeTitle: String, podcastName: String) -> String {
        let source = """
            Podcast: \(podcastName)
            Episode: \(episodeTitle)

            Transcript:
            \(transcript)
            """
        switch type {
        case .summary:
            return """
            Please provide a comprehensive summary of this podcast episode.

            \(source)

            Provide:
            1. A 2-3 paragraph summary
            2. Main topics discussed (bullet points)
            3. Key takeaways (bullet points)
            4. Who would benefit from this episode
            """

        case .highlights:
            return """
            Please identify the key highlights from this podcast episode.

            \(source)

            Provide:
            1. Top 5 highlights or key moments
            2. The best quote from the episode
            3. Any action items mentioned
            4. Interesting or surprising facts
            """

        case .entities:
            return """
            Please extract all named entities from this podcast episode.

            \(source)

            List:
            1. People mentioned (names, roles if known)
            2. Organizations or companies
            3. Products or services
            4. Locations
            5. Books, articles, or resources mentioned
            """

        case .fullAnalysis:
            return """
            Please provide a complete analysis of this podcast episode.

            \(source)

            Provide a comprehensive analysis including:
            1. Executive Summary (2-3 paragraphs)
            2. Main Topics Discussed (with details)
            3. Key Insights and Learnings
            4. Notable Quotes
            5. Actionable Advice (if any)
            6. People and Organizations Mentioned
            7. Conclusion and Recommendations
            """

        case .askQuestion:
            return """
            Based on this podcast transcript, please answer questions about the content.

            \(source)

            (User will ask their question after this prompt)
            """
        }
    }
}

// MARK: - Get Transcript Intent

/// Intent to get the current episode's transcript for use in Shortcuts
struct GetCurrentTranscriptIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Current Transcript"
    static let description = IntentDescription(
        "Get the transcript of the currently playing podcast episode"
    )

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        // Get the current episode's transcript from the audio manager
        let transcript = try await getCurrentTranscript()
        return .result(value: transcript)
    }

    @MainActor
    private func getCurrentTranscript() throws -> String {
        guard let episode = AudioManager.shared.currentEpisode else {
            throw PodcastIntentError.nothingPlaying
        }

        // Transcripts live in SwiftData (TranscriptStore), not caption files.
        if let text = TranscriptStore.shared.plainText(
            episodeTitle: episode.title, podcastTitle: episode.podcastTitle
        ), !text.isEmpty {
            return text
        }

        throw PodcastIntentError.noTranscript
    }
}

// MARK: - Save Analysis Result Intent

/// Intent to receive analysis results back from Shortcuts
struct SaveAnalysisResultIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Analysis Result"
    static let description = IntentDescription(
        "Save the AI analysis result back to the podcast episode"
    )

    @Parameter(title: "Analysis Result", description: "The AI-generated analysis text")
    var analysisResult: String

    @Parameter(title: "Analysis Type", description: "Type of analysis performed")
    var analysisType: AnalysisTypeEntity

    func perform() async throws -> some IntentResult {
        // Save the result to the shared cache or notify the app
        await saveAnalysisResult(analysisResult, type: analysisType.type)
        return .result()
    }

    @MainActor
    private func saveAnalysisResult(_ result: String, type: ShortcutAnalysisType) {
        // Post notification with the result
        NotificationCenter.default.post(
            name: .shortcutsAnalysisCompleted,
            object: nil,
            userInfo: [
                "result": result,
                "analysisType": type.rawValue
            ]
        )
    }
}

// MARK: - Analysis Type Entity

enum ShortcutAnalysisType: String, Codable, CaseIterable, Sendable {
    case summary = "Summary"
    case highlights = "Highlights"
    case entities = "Entities"
    case fullAnalysis = "Full Analysis"
    case askQuestion = "Ask Question"

    /// What people read. The raw value is what saved shortcuts store.
    nonisolated var title: LocalizedStringResource {
        switch self {
        case .summary: "Summary"
        case .highlights: "Highlights"
        case .entities: "Entities"
        case .fullAnalysis: "Full Analysis"
        case .askQuestion: "Ask Question"
        }
    }
}

// MARK: - Errors

/// Thrown rather than returned, so Siri and Shortcuts don't report success or
/// hand the sentence to the next action as if it were the result.
nonisolated enum PodcastIntentError: Error, CustomLocalizedStringResourceConvertible {
    case nothingPlaying
    case nothingToResume
    case noTranscript
    case libraryUnavailable
    case showNotFound
    case noPlayableEpisode
    case nothingUpNext

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .nothingPlaying: "No episode is currently playing."
        case .nothingToResume: "There is no episode to resume yet."
        case .noTranscript: "No transcript available for this episode."
        case .libraryUnavailable: "Your library isn't available. Open DoDo and try again."
        case .showNotFound: "That podcast is no longer in your library."
        case .noPlayableEpisode: "That podcast has no episode to play."
        case .nothingUpNext: "There is no next episode to play right now."
        }
    }
}

struct AnalysisTypeEntity: AppEntity, Sendable {
    var id: String { type.rawValue }
    var type: ShortcutAnalysisType

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Analysis Type")
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: type.title)
    }

    static var defaultQuery: AnalysisTypeQuery { AnalysisTypeQuery() }

    init(type: ShortcutAnalysisType) {
        self.type = type
    }
}

struct AnalysisTypeQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [AnalysisTypeEntity] {
        identifiers.compactMap { id in
            ShortcutAnalysisType(rawValue: id).map { AnalysisTypeEntity(type: $0) }
        }
    }

    func suggestedEntities() async throws -> [AnalysisTypeEntity] {
        ShortcutAnalysisType.allCases.map { AnalysisTypeEntity(type: $0) }
    }

    func defaultResult() async -> AnalysisTypeEntity? {
        AnalysisTypeEntity(type: .summary)
    }
}

// MARK: - Siri Playback Intents

/// Intent to play the last episode or resume playback
struct PlayLastEpisodeIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play My Podcast"
    static let description = IntentDescription(
        "Resume playback of the last podcast episode or start a new one"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        try SiriPlaybackController.play()
        return .result()
    }
}

/// Intent to play or pause the current episode
struct PlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play/Pause Podcast"
    static let description = IntentDescription(
        "Toggle playback of the current podcast episode"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        try SiriPlaybackController.togglePlayPause()
        // The system redraws the card by itself, but only seconds later.
        NowPlayingSnippetIntent.reload()
        return .result()
    }
}

/// Intent to pause playback
struct PausePodcastIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Pause Podcast"
    static let description = IntentDescription(
        "Pause the currently playing podcast episode"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        SiriPlaybackController.pause()
        return .result()
    }
}

/// Intent to skip forward in the current episode
struct SkipForwardIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Skip Forward"
    static let description = IntentDescription(
        "Skip forward in the current episode"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        SiriPlaybackController.skipForward()
        return .result()
    }
}

/// Intent to skip backward in the current episode
struct SkipBackwardIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Skip Backward"
    static let description = IntentDescription(
        "Skip backward in the current episode"
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        SiriPlaybackController.skipBackward()
        return .result()
    }
}

/// "What's next?": reads the next few items out.
struct UpNextIntent: AppIntent {
    static let title: LocalizedStringResource = "What's Next"
    static let description = IntentDescription("Tells you what plays next")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let titles = AudioManager.shared.nextItems.prefix(3).map(\.title)
        guard !titles.isEmpty else { return .result(dialog: "Nothing is up next.") }
        return .result(dialog: "Up next: \(titles.formatted(.list(type: .and)))")
    }
}

struct PlayNextEpisodeIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Next Episode"
    static let description = IntentDescription("Moves on to the next item in the queue")

    @MainActor
    func perform() async throws -> some IntentResult {
        guard AudioManager.shared.playUpNext() else { throw PodcastIntentError.nothingUpNext }
        return .result()
    }
}

struct ClearQueueIntent: AppIntent {
    static let title: LocalizedStringResource = "Clear Queue"
    static let description = IntentDescription("Removes everything from the queue")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !AudioManager.shared.queue.isEmpty else { return .result(dialog: "Your queue is already empty.") }
        try await requestConfirmation(
            actionName: .custom(
                acceptLabel: "Clear", acceptAlternatives: [], denyLabel: "Cancel", denyAlternatives: [],
                destructive: true),
            dialog: "Remove everything from your queue?")
        AudioManager.shared.clearQueue()
        return .result(dialog: "Your queue is empty now.")
    }
}

/// "What's playing?": answers with the episode and a card to control it from.
struct WhatsPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "What's Playing"
    static let description = IntentDescription(
        "Shows the current podcast episode with playback controls"
    )

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        guard let item = AudioManager.shared.nowPlayingItem else {
            return .result(dialog: "Nothing is playing.", snippetIntent: NowPlayingSnippetIntent())
        }
        return .result(
            dialog: "\(item.title), from \(item.subtitle)",
            snippetIntent: NowPlayingSnippetIntent())
    }
}

/// The card behind `WhatsPlayingIntent`. The system runs it again after each
/// button on it, so it only reads.
struct NowPlayingSnippetIntent: SnippetIntent {
    static let title: LocalizedStringResource = "Now Playing"
    static let isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetView {
        let player = AudioManager.shared
        var artwork: PlatformImage?
        if let address = player.nowPlayingItem?.imageURL,
            let url = URL(string: AppleArtworkURL.canonical(address)) {
            // The card is drawn once, so its artwork has to be loaded by then.
            artwork = try? await ImagePipeline.shared.image(
                for: ImageRequest(url: url, processors: [.resize(width: 80)]))
        }
        return .result(
            view: NowPlayingSnippetView(
                item: player.nowPlayingItem, isPlaying: player.isPlaying, artwork: artwork))
    }
}

// MARK: - Podcast App Entity (Siri: "Play <Podcast Name> in DoDo")

/// Lightweight Sendable snapshot of a subscribed podcast, suitable for
/// passing across the AppIntents boundary. The id is the RSS URL — stable
/// across renames and matches `PodcastInfo.id`.
@AppEntity(schema: .audio.podcastShow)
struct PodcastAppEntity: Sendable {
    let id: String
    var title: String
    var showDescription: String?
    var imageURL: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", image: URL(string: imageURL).map { .init(url: $0) })
    }

    static var defaultQuery: PodcastEntityQuery { PodcastEntityQuery() }
}

extension PodcastAppEntity {
    /// Reads the `imageURL` mirror column, not `podcastInfo.imageURL` — the
    /// latter decodes the whole episode blob per podcast just for one string.
    @MainActor
    init(_ model: PodcastInfoModel) {
        id = model.rssUrl
        imageURL = model.imageURL
        title = model.title
    }
}

struct PodcastEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [PodcastAppEntity] {
        let needles = Set(identifiers)
        return AppIntentsModelStore.subscribedPodcasts { needles.contains($0.rssUrl) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [PodcastAppEntity] {
        // Case/diacritic-insensitive and locale-aware, unlike lowercased().contains.
        AppIntentsModelStore.subscribedPodcasts { $0.title.localizedStandardContains(string) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PodcastAppEntity] {
        AppIntentsModelStore.subscribedPodcasts()
    }
}

/// Intent: play the latest episode of a specific subscribed podcast by name.
/// Resumes from the last saved playback position if any; otherwise starts fresh.
struct PlayPodcastByNameIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Podcast"
    static let description = IntentDescription(
        "Play the latest episode of a specific subscribed podcast"
    )

    @Parameter(title: "Podcast")
    var podcast: PodcastAppEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$podcast)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let container = AppIntentsModelStore.container else {
            throw PodcastIntentError.libraryUnavailable
        }
        let context = container.mainContext

        let rssUrl = podcast.id
        let podcastDescriptor = FetchDescriptor<PodcastInfoModel>(
            predicate: #Predicate<PodcastInfoModel> { $0.rssUrl == rssUrl }
        )
        guard let model = try? context.fetch(podcastDescriptor).first else {
            throw PodcastIntentError.showNotFound
        }

        let sortedEpisodes = model.podcastInfo.episodes.sorted {
            ($0.pubDate ?? .distantPast) > ($1.pubDate ?? .distantPast)
        }
        guard let latest = sortedEpisodes.first(where: { ($0.audioURL ?? "").isEmpty == false }),
              let audioURL = latest.audioURL else { throw PodcastIntentError.noPlayableEpisode }

        AudioManager.shared.ensurePlaying(
            PlaybackEpisode(
                id: EpisodeKeyUtils.makeKey(podcastTitle: model.title, episodeTitle: latest.title),
                title: latest.title,
                podcastTitle: model.title,
                audioURL: audioURL,
                imageURL: latest.imageURL ?? model.imageURL,
                episodeDescription: latest.podcastEpisodeDescription,
                pubDate: latest.pubDate,
                duration: latest.duration,
                guid: latest.guid
            )
        )

        return .result()
    }
}

/// Process-wide ModelContainer for AppIntents that need to read podcasts
/// outside the App's `.modelContainer` injection. Injected from
/// PodcastAnalyzerApp.init — intents run in the app process, so the App
/// struct has always initialized before perform(). A self-built container
/// here would open `default.store`, a DIFFERENT file from the app's named
/// "local"/"cloud" stores, and serve stale pre-migration data to Siri.
@MainActor
enum AppIntentsModelStore {
    static var container: ModelContainer?

    /// Subscribed podcasts, most recently updated first. Filtered in memory —
    /// a subscription list is small.
    static func subscribedPodcasts(
        where include: (PodcastInfoModel) -> Bool = { _ in true }
    ) -> [PodcastAppEntity] {
        guard let context = container?.mainContext else { return [] }
        let descriptor = FetchDescriptor<PodcastInfoModel>(
            predicate: #Predicate<PodcastInfoModel> { $0.isSubscribed },
            sortBy: [SortDescriptor(\.lastUpdated, order: .reverse)]
        )
        return ((try? context.fetch(descriptor)) ?? []).filter(include).map(PodcastAppEntity.init)
    }
}

@MainActor
private enum SiriPlaybackController {
    static func play() throws {
        guard AudioManager.shared.nowPlayingItem != nil else {
            throw PodcastIntentError.nothingToResume
        }
        AudioManager.shared.resume()
    }

    static func togglePlayPause() throws {
        let audioManager = AudioManager.shared
        if audioManager.isPlaying {
            audioManager.pause()
        } else {
            try play()
        }
    }

    static func pause() {
        AudioManager.shared.pause()
    }

    static func skipForward() {
        AudioManager.shared.skipForward()
    }

    static func skipBackward() {
        AudioManager.shared.skipBackward()
    }
}

// MARK: - App Shortcuts Provider

/// The system allows ten. Importing and the two transcript actions are left
/// out: they need text handed to them, so they only make sense in Shortcuts.
struct PodcastAnalyzerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayLastEpisodeIntent(),
            phrases: [
                "Play my podcast with \(.applicationName)",
                "Resume podcast in \(.applicationName)",
                "Play podcast using \(.applicationName)",
                "Continue listening with \(.applicationName)",
                "Resume playback with \(.applicationName)",
                "Play the current podcast in \(.applicationName)"
            ],
            shortTitle: "Play Podcast",
            systemImageName: "play.fill"
        )

        AppShortcut(
            intent: PlayPodcastByNameIntent(),
            phrases: [
                // Reserved verb pattern: ALL "Play <X>" utterances must route to the
                // literal PlayLastEpisodeIntent ("Play podcast using DoDo" → resume).
                // Any "Play \(\.$podcast)" template here causes Siri's NL matcher to
                // fuzzy-extract the literal word "podcast" as a parameter value and
                // prompt "Which one?". Use "Listen to" / "Open" verbs instead — they
                // are exclusive to the parameterized intent and never collide.
                "Listen to \(\.$podcast) in \(.applicationName)",
                "Listen to \(\.$podcast) on \(.applicationName)",
                "Listen to \(\.$podcast) using \(.applicationName)",
                "Open \(\.$podcast) in \(.applicationName)",
                "Open \(\.$podcast) on \(.applicationName)"
            ],
            shortTitle: "Listen to Podcast",
            systemImageName: "play.circle.fill"
        )

        AppShortcut(
            intent: PlayPauseIntent(),
            phrases: [
                "Play pause \(.applicationName)",
                "Toggle playback in \(.applicationName)",
                "Play or pause \(.applicationName)",
                "Control podcast playback in \(.applicationName)"
            ],
            shortTitle: "Play/Pause",
            systemImageName: "playpause.fill"
        )

        AppShortcut(
            intent: PausePodcastIntent(),
            phrases: [
                "Pause \(.applicationName)",
                "Pause podcast in \(.applicationName)",
                "Stop podcast in \(.applicationName)",
                "Pause playback in \(.applicationName)"
            ],
            shortTitle: "Pause",
            systemImageName: "pause.fill"
        )

        AppShortcut(
            intent: SkipForwardIntent(),
            phrases: [
                "Skip forward in \(.applicationName)",
                "Skip ahead in \(.applicationName)",
                "Fast forward podcast in \(.applicationName)"
            ],
            shortTitle: "Skip Forward",
            systemImageName: "goforward"
        )

        AppShortcut(
            intent: SkipBackwardIntent(),
            phrases: [
                "Skip backward in \(.applicationName)",
                "Go back in \(.applicationName)",
                "Rewind podcast in \(.applicationName)"
            ],
            shortTitle: "Skip Backward",
            systemImageName: "gobackward"
        )

        AppShortcut(
            intent: UpNextIntent(),
            phrases: [
                "What's next in \(.applicationName)",
                "What's up next in \(.applicationName)",
                "What's in my \(.applicationName) queue"
            ],
            shortTitle: "What's Next",
            systemImageName: "list.bullet"
        )

        AppShortcut(
            intent: PlayNextEpisodeIntent(),
            phrases: [
                "Next episode in \(.applicationName)",
                "Skip to the next episode in \(.applicationName)",
                "Play the next episode in \(.applicationName)"
            ],
            shortTitle: "Play Next Episode",
            systemImageName: "forward.end.fill"
        )

        AppShortcut(
            intent: ClearQueueIntent(),
            phrases: [
                "Clear my \(.applicationName) queue",
                "Clear the queue in \(.applicationName)",
                "Empty the queue in \(.applicationName)"
            ],
            shortTitle: "Clear Queue",
            systemImageName: "text.badge.xmark"
        )

        AppShortcut(
            intent: WhatsPlayingIntent(),
            phrases: [
                "What's playing in \(.applicationName)",
                "What's playing on \(.applicationName)",
                "Show the current episode in \(.applicationName)"
            ],
            shortTitle: "What's Playing",
            systemImageName: "waveform"
        )
    }
}

// MARK: - Notification Names

extension Notification.Name {
    static let shortcutsAnalysisCompleted = Notification.Name("shortcutsAnalysisCompleted")
}
