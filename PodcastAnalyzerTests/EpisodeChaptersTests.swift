//
//  EpisodeChaptersTests.swift
//  PodcastAnalyzerTests
//
//  Where chapters come from, and which lines of show notes count as one. A
//  wrong list is worse than none: it labels the audio with the wrong topic.
//

import AVFoundation
import Foundation
import Testing

@testable import PodcastAnalyzer

private final class BundleToken {}

/// Six seconds of tone with ID3 chapters at 0, 2 and 4 seconds.
nonisolated func chapteredAudioURL() throws -> URL {
    try #require(Bundle(for: BundleToken.self).url(forResource: "chapters", withExtension: "mp3"))
}

@MainActor
@Suite("Episode chapters")
struct EpisodeChaptersTests {

    private func notes(_ html: String, duration: TimeInterval = 0) -> [String] {
        EpisodeChapters.inShowNotes(html, duration: duration).map { "\(Int($0.start)) \($0.title)" }
    }

    // MARK: - Show notes

    @Test("Each way shows write a timestamped line gives the same chapter", arguments: [
        "12:34 Topic", "(12:34) Topic", "[00:12:34] Topic", "【12:34】Topic", "12:34｜Topic",
        "12:34-Topic", "12:34 – 20:00 Topic", "• 12:34: Topic", "⛺12:34\u{A0}Topic", "12：34 Topic",
    ])
    func acceptsLineStyles(line: String) {
        #expect(notes("00:00 Start\n\(line)\n1:02:03 End") == ["0 Start", "754 Topic", "3723 End"])
    }

    @Test("HTML paragraphs, breaks and list items each hold one chapter")
    func readsHTML() {
        let html = """
            <p>Today&rsquo;s show</p><p><a href="x">00:00</a> Hello &amp; welcome<br/>05:30 <b>News</b></p>\
            <ul><li>10:00 Q&amp;A</li></ul><p>Thanks!</p>
            """
        #expect(notes(html) == ["0 Hello & welcome", "330 News", "600 Q&A"])
    }

    @Test("A title that starts with a quote mark or a number keeps it")
    func keepsTitlePunctuation() {
        #expect(notes("0:00 「開場」\n1:00 《書名》\n2:00 3 questions") == ["0 「開場」", "60 《書名》", "120 3 questions"])
    }

    @Test("Clock times in event notices are not chapters")
    func ignoresClockTimes() {
        #expect(notes("▸ 11/20（五）19:30\n▸ 11/21（六）14:30\n2/13 15:00 台中 大劇院\n每週三 20:00 直播").isEmpty)
        #expect(notes("14:00 西門紅樓\n12:00正式開始\n11:00 開始發放號碼牌").isEmpty, "they don't climb")
        #expect(notes("Listen at 12:30.\nBack at 14:10 with more.").isEmpty)
    }

    @Test("Two timestamps are not enough to call it a chapter list")
    func needsThree() {
        #expect(notes("00:00 A\n10:00 B").isEmpty)
    }

    @Test("Reading stops at a second list or past the end of the episode")
    func stopsWhereTheListEnds() {
        #expect(notes("0:00 一\n1:00 二\n2:00 三\n0:00 One\n1:00 Two\n2:00 Three") == ["0 一", "60 二", "120 三"])
        #expect(notes("0:00 A\n1:00 B\n2:00 C\n20:00 Live every Wednesday", duration: 600) == ["0 A", "60 B", "120 C"])
    }

    // MARK: - Feed file

    @Test("The chapters file is read in order, without artwork-only or untitled entries")
    func parsesChaptersFile() throws {
        let json = """
            {"version": "1.2.0", "chapters": [
              {"startTime": 90.5, "title": "Second"},
              {"startTime": 0, "title": "First", "img": "https://example.com/1.jpg"},
              {"startTime": 30, "title": "Picture change", "toc": false},
              {"startTime": 200, "img": "https://example.com/2.jpg"}
            ]}
            """
        #expect(try EpisodeChapters.parseChaptersFile(Data(json.utf8)) == [
            EpisodeChapter(start: 0, title: "First"), EpisodeChapter(start: 90.5, title: "Second"),
        ])
        #expect(try EpisodeChapters.parseChaptersFile(Data(#"{"chapters":[{"startTime":0,"title":"All"}]}"#.utf8)).isEmpty)
    }

    @Test("The feed's chapters tag reaches the episode it belongs to")
    func feedCarriesChaptersURL() async throws {
        let feed = """
            <?xml version="1.0" encoding="UTF-8"?>
            <rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0" xmlns:psc="http://podlove.org/simple-chapters">
              <channel>
                <title>Show</title>
                <item><title>One</title><guid>ep-1</guid>
                  <podcast:chapters url="https://example.com/1.json" type="application/json+chapters"/></item>
                <item><title>Two</title><guid>ep-2</guid>
                  <psc:chapters version="1.2"><psc:chapter start="0" title="A"/></psc:chapters></item>
              </channel>
            </rss>
            """
        let podcast = try await PodcastRssService().parseRSSPodcast(from: Data(feed.utf8), rssUrl: "https://example.com/feed")
        #expect(podcast.episodes.map(\.chaptersURL) == ["https://example.com/1.json", nil])
    }

    // MARK: - Audio file

    @Test("Chapters in the audio file win over the show notes")
    func embeddedChaptersWin() async throws {
        let chapters = await EpisodeChapters.load(
            from: AVURLAsset(url: try chapteredAudioURL()), chaptersURL: nil,
            showNotes: "0:00 A\n0:01 B\n0:03 C", duration: 6)
        #expect(chapters.map(\.title) == ["Intro", "台股觀察", "Q&A"])
        #expect(chapters.map(\.start) == [0, 2, 4])
    }

    @Test("An unreadable file falls back to the show notes")
    func fallsBackToShowNotes() async {
        let chapters = await EpisodeChapters.load(
            from: AVURLAsset(url: URL(fileURLWithPath: "/nowhere.mp3")), chaptersURL: nil,
            showNotes: "0:00 A\n1:00 B\n2:00 C", duration: 600)
        #expect(chapters.map(\.title) == ["A", "B", "C"])
    }

    @Test("The current chapter is the last one started, and none before the first")
    func currentChapter() {
        let chapters = [EpisodeChapter(start: 10, title: "A"), EpisodeChapter(start: 20, title: "B")]
        #expect(chapters.chapter(at: 5) == nil)
        #expect(chapters.chapter(at: 10)?.title == "A")
        #expect(chapters.chapter(at: 19.9)?.title == "A")
        #expect(chapters.chapter(at: 500)?.title == "B")
    }
}
