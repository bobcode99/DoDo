//
//  DoDoWatchTests.swift
//  DoDoWatchTests
//
//  Runs on a watchOS simulator inside the DoDoWatch app. Covers the logic the
//  watch screens rely on: what Up Next shows, which phone update wins, how a
//  phone context decodes, and which file an episode plays from.
//

import Foundation
import SwiftData
import Testing
@testable import DoDoWatch

@MainActor
@Suite("Up Next on the watch")
struct UpNextMergeTests {

    private func phone(_ title: String) -> PlaybackEpisode {
        PlaybackEpisode(
            id: "Show\u{1F}\(title)", title: title, podcastTitle: "Show",
            audioURL: "https://example.com/\(title).mp3")
    }

    private func queued(_ title: String) -> WatchPlayableEpisode {
        WatchPlayableEpisode(playbackEpisode: phone(title))
    }

    @Test("The Play Next queue leads, then the phone's list in its order")
    func queueThenPhone() {
        let merged = HomeView.merged(queue: [queued("Q")], phoneUpNext: [phone("A"), phone("B")])
        #expect(merged.map(\.title) == ["Q", "A", "B"])
    }

    @Test("An episode in both lists appears once, in its queue position")
    func dropsRepeats() {
        let merged = HomeView.merged(
            queue: [queued("B")], phoneUpNext: [phone("A"), phone("B"), phone("A")])
        #expect(merged.map(\.title) == ["B", "A"])
    }

    @Test("With nothing from either side the list is empty")
    func empty() {
        #expect(HomeView.merged(queue: [], phoneUpNext: []).isEmpty)
    }
}

@MainActor
@Suite("Phone context")
struct PhoneContextTests {

    private func snapshot(at date: Date, time: TimeInterval = 10) -> WidgetPlaybackData {
        WidgetPlaybackData(
            episodeTitle: "Ep", podcastTitle: "Show", imageURL: nil, audioURL: nil,
            currentTime: time, duration: 100, isPlaying: true, lastUpdated: date)
    }

    @Test("A late context older than the shown one is ignored")
    func olderSnapshotLoses() {
        let now = Date.now
        #expect(!WatchSessionManager.isNewer(snapshot(at: now.addingTimeInterval(-5)), than: snapshot(at: now)))
        #expect(WatchSessionManager.isNewer(snapshot(at: now.addingTimeInterval(5)), than: snapshot(at: now)))
        #expect(WatchSessionManager.isNewer(snapshot(at: now), than: nil))
    }

    @Test("Both parts decode from one context")
    func decodesBoth() throws {
        let encoder = JSONEncoder()
        let upNext = [PlaybackEpisode(id: "Show\u{1F}A", title: "A", podcastTitle: "Show", audioURL: "u")]
        let context: [String: Any] = [
            WatchMessageKey.nowPlaying: try encoder.encode(snapshot(at: .now, time: 42)),
            WatchMessageKey.upNext: try encoder.encode(upNext),
        ]

        let decoded = PhoneContext(context)

        #expect(decoded.nowPlaying?.currentTime == 42)
        #expect(decoded.upNext?.map(\.title) == ["A"])
    }

    @Test("A context from an older phone build has no Up Next, which leaves the list alone")
    func missingUpNextIsNil() throws {
        let context: [String: Any] = [
            WatchMessageKey.nowPlaying: try JSONEncoder().encode(snapshot(at: .now))
        ]
        let decoded = PhoneContext(context)
        #expect(decoded.nowPlaying != nil)
        #expect(decoded.upNext == nil, "nil, not [] — an empty list would wipe the rows")
    }
}

@MainActor
@Suite("Watch episode")
struct WatchPlayableEpisodeTests {

    private let episode = WatchPlayableEpisode(
        id: "x", title: "Ep 1", podcastTitle: "Show", audioURL: "https://example.com/1.mp3")

    @Test("Progress key matches the phone's composite key")
    func progressKey() {
        #expect(episode.progressKey == "Show\u{1F}Ep 1")
    }

    @Test("An episode with no art of its own shows the show's")
    func fallsBackToShowArt() {
        let bare = PodcastEpisodeInfo(title: "Ep", audioURL: "https://example.com/1.mp3")
        let own = PodcastEpisodeInfo(title: "Ep", audioURL: "https://example.com/1.mp3", imageURL: "ep.jpg")
        #expect(WatchPlayableEpisode(episode: bare, podcastTitle: "Show", podcastImageURL: "show.jpg")?.imageURL == "show.jpg")
        #expect(WatchPlayableEpisode(episode: own, podcastTitle: "Show", podcastImageURL: "show.jpg")?.imageURL == "ep.jpg")
    }

    @Test("Survives a relaunch: encodes and decodes unchanged")
    func codableRoundTrip() throws {
        var saved = episode
        saved.imageURL = "https://example.com/art.jpg"
        let data = try JSONEncoder().encode(saved)
        #expect(try JSONDecoder().decode(WatchPlayableEpisode.self, from: data) == saved)
    }

    @Test("Plays the downloaded file when it exists, the stream otherwise")
    func prefersLocalFile() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp3")
        try Data([0]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        var downloaded = episode
        downloaded.localPath = file.path(percentEncoded: false)
        #expect(downloaded.playbackURL?.isFileURL == true)

        var missing = episode
        missing.localPath = "/nonexistent/\(UUID().uuidString).mp3"
        #expect(missing.playbackURL?.absoluteString == "https://example.com/1.mp3", "a vanished file falls back to streaming")
    }
}

@MainActor
@Suite("Up Next after an episode ends")
struct AutoAdvanceTests {

    private let upNext = ["A", "B", "C", "D"].map {
        WatchPlayableEpisode(id: "Show\u{1F}\($0)", title: $0, podcastTitle: "Show", audioURL: "https://example.com/\($0).mp3")
    }

    @Test("Plays the next unfinished episode, skipping the one that just ended")
    func skipsFinished() async {
        let next = await WatchAudioPlayer.nextEpisode(
            from: upNext, excluding: "Show\u{1F}A", isCompleted: { $0 == "Show\u{1F}B" },
            isDownloaded: { _ in false }, isReachable: { _ in true })
        #expect(next?.title == "C")
    }

    @Test("Offline, the first episode already on the watch plays")
    func offlinePlaysDownloaded() async {
        let next = await WatchAudioPlayer.nextEpisode(
            from: upNext, excluding: "Show\u{1F}A", isCompleted: { _ in false },
            isDownloaded: { $0 == "Show\u{1F}D" }, isReachable: { _ in false })
        #expect(next?.title == "D")
    }

    @Test("Offline, only the first episode is checked over the network")
    func offlineChecksOnce() async {
        var checked: [String] = []
        _ = await WatchAudioPlayer.nextEpisode(
            from: upNext, excluding: "Show\u{1F}A", isCompleted: { _ in false },
            isDownloaded: { _ in false }, isReachable: { checked.append($0.title); return false })
        #expect(checked == ["B"])
    }

    @Test("A downloaded first episode plays without a network check")
    func downloadedSkipsCheck() async {
        var checked = 0
        let next = await WatchAudioPlayer.nextEpisode(
            from: upNext, excluding: "Show\u{1F}A", isCompleted: { _ in false },
            isDownloaded: { $0 == "Show\u{1F}B" }, isReachable: { _ in checked += 1; return true })
        #expect(next?.title == "B")
        #expect(checked == 0)
    }

    @Test("With nothing left to play, playback stops")
    func nothingLeft() async {
        let next = await WatchAudioPlayer.nextEpisode(
            from: upNext, excluding: "Show\u{1F}A", isCompleted: { _ in true },
            isDownloaded: { _ in true }, isReachable: { _ in true })
        #expect(next == nil)
    }
}

@MainActor
@Suite("Where the watch starts an episode")
struct ResumePositionTests {

    private let episode = WatchPlayableEpisode(
        id: "Show\u{1F}Ep", title: "Ep", podcastTitle: "Show", audioURL: "https://example.com/1.mp3")
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func live(_ time: TimeInterval, playing: Bool, secondsAgo: TimeInterval, title: String = "Ep") -> WidgetPlaybackData {
        WidgetPlaybackData(
            episodeTitle: title, podcastTitle: "Show", imageURL: nil, audioURL: nil, currentTime: time,
            duration: 3600, isPlaying: playing, lastUpdated: now.addingTimeInterval(-secondsAgo))
    }

    @Test("Paused on the iPhone after iCloud last synced: start where the iPhone stopped")
    func newerPhonePauseWins() {
        let start = WatchProgressStore.resumePosition(
            saved: 300, savedAt: now.addingTimeInterval(-600), live: live(900, playing: false, secondsAgo: 60),
            episode: episode, now: now)
        #expect(start == 900)
    }

    @Test("Still playing on the iPhone: start where it is now, not where it was sent")
    func playingPhoneIsExtrapolated() {
        let start = WatchProgressStore.resumePosition(
            saved: 300, savedAt: nil, live: live(900, playing: true, secondsAgo: 20), episode: episode, now: now)
        #expect(start == 920)
    }

    @Test("A \"playing\" the iPhone stopped reporting hours ago is not extrapolated")
    func stalePlayingPhoneStaysPut() {
        let start = WatchProgressStore.resumePosition(
            saved: 300, savedAt: nil, live: live(900, playing: true, secondsAgo: 7200), episode: episode, now: now)
        #expect(start == 900)
    }

    @Test("The iPhone resending an old pause doesn't beat a newer listen on the watch")
    func resentPauseLoses() {
        var resent = live(180, playing: false, secondsAgo: 1)
        resent.positionDate = now.addingTimeInterval(-3600)
        let start = WatchProgressStore.resumePosition(
            saved: 900, savedAt: now.addingTimeInterval(-60), live: resent, episode: episode, now: now)
        #expect(start == 900)
    }

    @Test("A newer listen on the watch, or another episode on the iPhone, keeps the saved position")
    func savedWinsOtherwise() {
        let older = WatchProgressStore.resumePosition(
            saved: 300, savedAt: now, live: live(900, playing: false, secondsAgo: 60), episode: episode, now: now)
        let other = WatchProgressStore.resumePosition(
            saved: 300, savedAt: nil, live: live(900, playing: false, secondsAgo: 1, title: "Other"),
            episode: episode, now: now)
        #expect(older == 300)
        #expect(other == 300)
    }
}

@MainActor
@Suite("Duplicate progress rows")
struct DuplicateProgressTests {

    @Test("The newest of two rows for one episode wins")
    func newestRowWins() throws {
        let container = try ModelContainer(
            for: PlaybackProgressModel.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        for (position, age) in [(100.0, 600.0), (900.0, 60.0), (200.0, 300.0)] {
            container.mainContext.insert(
                PlaybackProgressModel(
                    id: "dup", lastPlaybackPosition: position, updatedAt: Date.now.addingTimeInterval(-age)))
        }
        WatchProgressStore.shared.setModelContainer(container)

        #expect(WatchProgressStore.shared.position(for: "dup") == 900)
    }
}

@MainActor
@Suite("Watch face progress")
struct ComplicationSpanTests {

    private func state(position: TimeInterval, at date: Date) -> WatchComplicationState {
        WatchComplicationState(
            episodeTitle: "Ep", podcastTitle: "Show", progress: position / 3600, isPlaying: true,
            playingSpan: WatchComplicationState.span(position: position, duration: 3600, at: date))
    }

    @Test("Playing on costs no reload; a jump does")
    func reloadsOnlyOnJumps() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let first = state(position: 60, at: start)
        #expect(!state(position: 660, at: start.addingTimeInterval(600)).needsReload(replacing: first))
        #expect(state(position: 960, at: start.addingTimeInterval(600)).needsReload(replacing: first))
    }
}

@MainActor
@Suite("Hand-off to iPhone")
struct HandOffTests {

    @Test("The play command carries the episode and the watch's position intact")
    func playRoundTrip() throws {
        let episode = PlaybackEpisode(
            id: "Show\u{1F}Ep", title: "Ep", podcastTitle: "Show", audioURL: "https://example.com/1.mp3")
        let command = WatchCommand.play(episode, at: 754.5)
        let decoded = try JSONDecoder().decode(WatchCommand.self, from: JSONEncoder().encode(command))
        #expect(decoded == command)
    }
}

@MainActor
@Suite("Transcript from iPhone")
struct WatchTranscriptTests {

    @Test("The line being said is the last one that has begun")
    func activeLine() {
        let transcript = WatchTranscript(lines: [
            .init(start: 10, text: "one"), .init(start: 14, text: "two"),
        ])
        #expect(transcript.line(at: 5) == nil)
        #expect(transcript.line(at: 13.9)?.text == "one")
        #expect(transcript.line(at: 14)?.text == "two")
        #expect(transcript.line(at: 90)?.text == "two")
    }
}
