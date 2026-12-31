//
//  TranscriptDownloadStateTests.swift
//  PodcastAnalyzerTests
//
//  The transcript button on an episode row reads its whole appearance off this
//  state, and each value means something different to the user: "Transcript"
//  (fetch the publisher's), a spinner, a checkmark, or nothing at all. The
//  network leg needs a server, but the decision about which state an episode is
//  in — given what the feed advertised and what is on disk — does not.
//

import Foundation
import Testing

@testable import PodcastAnalyzer

@MainActor
@Suite("Transcript download state")
struct TranscriptDownloadStateTests {

    private let service = TranscriptDownloadService.shared

    /// Titles nothing has ever written a transcript for, so the on-disk check
    /// is a genuine miss rather than a leftover from another test.
    private func uniqueTitles() -> (podcast: String, episode: String) {
        let id = UUID().uuidString
        return ("TranscriptDownloadStateTests \(id)", "Episode \(id)")
    }

    // MARK: - Deciding the state

    @Test("An episode whose feed advertises a transcript offers it for download")
    func advertisedTranscriptIsAvailable() async {
        let (podcast, episode) = uniqueTitles()

        let state = await service.getDownloadState(
            episodeTitle: episode, podcastTitle: podcast,
            transcriptURL: "https://example.com/1.vtt", transcriptType: "text/vtt")

        #expect(state == .available(url: "https://example.com/1.vtt", type: "text/vtt"))
    }

    @Test("An episode with no transcript in its feed offers nothing")
    func noTranscriptInFeed() async {
        let (podcast, episode) = uniqueTitles()

        let state = await service.getDownloadState(
            episodeTitle: episode, podcastTitle: podcast,
            transcriptURL: nil, transcriptType: nil)

        #expect(state == .notAvailable)
    }

    @Test("A transcript URL with no type is offered: its format shows once it is loaded")
    func urlWithoutTypeIsOffered() async {
        let (podcast, episode) = uniqueTitles()

        let state = await service.getDownloadState(
            episodeTitle: episode, podcastTitle: podcast,
            transcriptURL: "https://example.com/1.vtt", transcriptType: nil)

        #expect(state == .available(url: "https://example.com/1.vtt", type: ""))
    }

    // MARK: - Errors

    @Test("A failed download names the status code that caused it")
    func failureNamesTheStatusCode() throws {
        let message = try #require(
            TranscriptDownloadError.downloadFailed(statusCode: 503).errorDescription)
        #expect(message.contains("503"))
    }

    @Test("A save failure carries the underlying reason rather than swallowing it")
    func saveFailureCarriesTheCause() throws {
        let underlying = URLError(.cannotCreateFile)
        let message = try #require(
            TranscriptDownloadError.saveFailed(underlying).errorDescription)

        #expect(message.contains(underlying.localizedDescription))
    }
}
