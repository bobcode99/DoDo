//
//  TranscriptHighlightTests.swift
//  PodcastAnalyzerTests
//
//  Validates the "which sentence/segment is currently playing" logic that
//  drives the transcript highlight + auto-scroll. These are pure functions
//  with no audio/UI dependencies — fast, deterministic, parallel-safe.
//

import CoreMedia
import Foundation
import Speech
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Transcript highlighting")
struct TranscriptHighlightTests {

    // MARK: - Fixtures

    private func seg(
        _ id: Int,
        start: TimeInterval,
        end: TimeInterval,
        text: String = "x"
    ) -> TranscriptSegment {
        TranscriptSegment(
            id: id,
            startTime: start,
            endTime: end,
            text: text,
            translatedText: nil
        )
    }

    /// Three contiguous sentences: [0..10], [10..20], [20..30].
    private func threeSentences() -> [TranscriptSentence] {
        [
            TranscriptSentence(id: 0, segments: [seg(0, start: 0, end: 10)]),
            TranscriptSentence(id: 10, segments: [seg(10, start: 10, end: 20)]),
            TranscriptSentence(id: 20, segments: [seg(20, start: 20, end: 30)]),
        ]
    }

    // MARK: - Sentence-level: activeID(at:)

    @Test("Empty transcript never highlights")
    func emptyTranscriptHasNoActive() {
        let sentences: [TranscriptSentence] = []
        #expect(sentences.activeID(at: 0) == nil)
        #expect(sentences.activeID(at: 100) == nil)
    }

    @Test("Time before the first sentence starts returns nil")
    func timeBeforeFirstSentenceReturnsNil() {
        let sentences = [
            TranscriptSentence(id: 0, segments: [seg(0, start: 5, end: 10)])
        ]
        #expect(sentences.activeID(at: 0) == nil)
        #expect(sentences.activeID(at: 4.999) == nil)
    }

    @Test("Exact start boundary picks that sentence (inclusive)")
    func exactStartBoundaryIsInclusive() {
        let sentences = threeSentences()
        #expect(sentences.activeID(at: 0) == 0)
        #expect(sentences.activeID(at: 10) == 10)
        #expect(sentences.activeID(at: 20) == 20)
    }

    @Test("Within a sentence keeps that sentence active")
    func withinSentenceStaysActive() {
        let sentences = threeSentences()
        #expect(sentences.activeID(at: 5) == 0)
        #expect(sentences.activeID(at: 15) == 10)
        #expect(sentences.activeID(at: 25) == 20)
    }

    @Test("Just past the last sentence keeps it highlighted, then the grace window expires")
    func pastEndStillHighlightsLast() {
        let sentences = threeSentences()  // last sentence ends at 30
        #expect(sentences.activeID(at: 30) == 20)
        #expect(sentences.activeID(at: 34.999) == 20, "inside the 5s grace window")

        // Past the grace window the audio is untranscribed outro / credits /
        // trailing ads, so the highlight clears instead of pinning the last
        // sentence lit for the rest of the episode.
        #expect(sentences.activeID(at: 35.001) == nil)
        #expect(sentences.activeID(at: 999) == nil)

        // The window is a parameter, so a caller can widen or disable it.
        #expect(sentences.activeID(at: 999, pastEndGrace: .infinity) == 20)
    }

    @Test("Gap between sentences holds the previous sentence (last-started)")
    func gapHoldsPreviousSentence() {
        // [0..5] then [10..15] — at t=7 nothing is being spoken, but the
        // last sentence to have started is sentence 0.
        let sentences = [
            TranscriptSentence(id: 0, segments: [seg(0, start: 0, end: 5)]),
            TranscriptSentence(id: 10, segments: [seg(10, start: 10, end: 15)]),
        ]
        #expect(sentences.activeID(at: 7) == 0)
        #expect(sentences.activeID(at: 9.999) == 0)
        #expect(sentences.activeID(at: 10) == 10)
    }

    @Test(
        "Binary search agrees with a linear last-started oracle at many times",
        arguments: [
            -1.0, 0.0, 0.001, 1.2, 2.4, 2.5, 5.0, 8.0, 10.0, 12.1,
            16.7, 22.5, 31.7, 55.5, 100.0, 100.5, 1_000.0,
        ] as [TimeInterval]
    )
    func binarySearchMatchesLinearOracle(time: TimeInterval) {
        // 20 sentences with strictly increasing, non-uniform start times.
        let starts: [TimeInterval] = [
            0, 1.2, 2.5, 4.0, 5.3, 6.8, 8.2, 10.0, 12.1, 14.4,
            16.7, 19.0, 22.5, 25.0, 28.3, 31.7, 40.0, 55.5, 78.0, 100.0,
        ]
        let sentences = starts.enumerated().map { i, start in
            TranscriptSentence(id: i, segments: [seg(i, start: start, end: start + 1)])
        }
        // The oracle models the same past-end grace the binary search applies:
        // the last sentence ends at 101, so anything past 106 clears.
        let pastEnd = sentences.last.map { time > $0.endTime + 5 } ?? true
        let oracle = pastEnd ? nil : sentences.last { $0.startTime <= time }?.id
        #expect(sentences.activeID(at: time) == oracle)
    }

    // MARK: - Segment-level: TranscriptSentence.activeSegmentIndex(at:)

    @Test("Single-segment sentence is its own active segment from its start onward")
    func singleSegmentSentence() {
        let sentence = TranscriptSentence(id: 0, segments: [seg(0, start: 0, end: 5)])
        #expect(sentence.activeSegmentIndex(at: 0) == 0)
        #expect(sentence.activeSegmentIndex(at: 2.5) == 0)
        #expect(sentence.activeSegmentIndex(at: 5) == 0)
        #expect(sentence.activeSegmentIndex(at: 100) == 0)
    }

    @Test("Multi-segment sentence advances using last-started semantics")
    func multiSegmentLastStarted() {
        let sentence = TranscriptSentence(id: 0, segments: [
            seg(0, start: 0, end: 1),
            seg(1, start: 1, end: 2),
            seg(2, start: 2, end: 3),
            seg(3, start: 3, end: 4),
        ])
        #expect(sentence.activeSegmentIndex(at: 0) == 0)
        #expect(sentence.activeSegmentIndex(at: 0.999) == 0)
        #expect(sentence.activeSegmentIndex(at: 1.0) == 1)
        #expect(sentence.activeSegmentIndex(at: 2.5) == 2)
        #expect(sentence.activeSegmentIndex(at: 3.999) == 3)
        #expect(sentence.activeSegmentIndex(at: 1_000) == 3)
    }

    @Test("Time before the sentence's first segment returns nil")
    func timeBeforeFirstSegmentReturnsNil() {
        let sentence = TranscriptSentence(id: 5, segments: [
            seg(5, start: 5, end: 6),
            seg(6, start: 6, end: 7),
        ])
        #expect(sentence.activeSegmentIndex(at: 0) == nil)
        #expect(sentence.activeSegmentIndex(at: 4.999) == nil)
        #expect(sentence.activeSegmentIndex(at: 5) == 0)
    }

    // MARK: - Producer precondition

    /// `activeID(at:)` is a binary search and only returns the correct answer
    /// when sentences are sorted by `startTime`. The grouping algorithm is the
    /// sole producer of sentence arrays in the app, so this test pins the
    /// contract: grouping must emit strictly time-sorted sentences.
    @Test("Grouping emits strictly increasing sentence start times")
    func groupingIsTimeSorted() throws {
        let segments = (0..<50).map { i in
            // ~17 sentences: a sentence-ending period every 3rd segment.
            seg(
                i,
                start: TimeInterval(i),
                end: TimeInterval(i + 1),
                text: i % 3 == 2 ? "end." : "word"
            )
        }
        let sentences = TranscriptGrouping.groupIntoSentences(segments)
        try #require(sentences.count >= 2)
        for i in 1..<sentences.count {
            #expect(sentences[i].startTime > sentences[i - 1].startTime)
        }
    }

    // MARK: - Sentence identity

    /// Cue numbers come from the file, so a concatenated or hand-edited SRT can
    /// repeat them. Everything keyed by sentence id (lookups, scroll targets,
    /// row identity) must still see distinct ids.
    @Test("Sentence ids stay unique when the SRT repeats cue numbers")
    func sentenceIDsAreUniqueWhenCueNumbersRepeat() throws {
        let srt = """
        1
        00:00:00,000 --> 00:00:02,000
        First part.

        1
        00:00:10,000 --> 00:00:12,000
        Second part.

        2
        00:00:20,000 --> 00:00:22,000
        Third part.

        """
        let segments = SRTParser.parseSegments(from: srt)
        try #require(segments.count == 3)
        let sentences = TranscriptGrouping.groupIntoSentences(segments)
        try #require(sentences.count == 3)
        #expect(Set(sentences.map(\.id)).count == 3)
        #expect(sentences.map(\.text) == ["First part.", "Second part.", "Third part."])
    }

    @Test("Sentence ids are the first segment's id when cue numbers are unique")
    func sentenceIDsFollowFirstSegmentWhenUnique() {
        let segments = [
            seg(4, start: 0, end: 1, text: "One."),
            seg(7, start: 1, end: 2, text: "Two."),
        ]
        let sentences = TranscriptGrouping.groupIntoSentences(segments)
        #expect(sentences.map(\.id) == [4, 7])
    }

    // MARK: - Music marker isolation

    /// A `[♪ Music]` segment between speech segments must form its own
    /// sentence — never get concatenated with neighbouring speech.
    @Test("Music marker between speech becomes its own sentence")
    func musicMarkerStandsAlone() throws {
        let segments = [
            seg(0, start: 0, end: 1, text: "Hello world"),
            seg(1, start: 1, end: 4, text: MusicDetectionService.markerText),
            seg(2, start: 4, end: 5, text: "After music"),
        ]
        let sentences = TranscriptGrouping.groupIntoSentences(segments)
        try #require(sentences.count == 3)
        #expect(sentences[0].text == "Hello world")
        #expect(sentences[1].text == MusicDetectionService.markerText)
        #expect(sentences[2].text == "After music")
    }

    @Test("Music marker at the start of the transcript stands alone")
    func markerAtStartStandsAlone() throws {
        let segments = [
            seg(0, start: 0, end: 3, text: MusicDetectionService.markerText),
            seg(1, start: 3, end: 4, text: "Hello"),
        ]
        let sentences = TranscriptGrouping.groupIntoSentences(segments)
        try #require(sentences.count == 2)
        #expect(sentences[0].text == MusicDetectionService.markerText)
        #expect(sentences[1].text == "Hello")
    }

    @Test("Consecutive music markers each become their own sentence")
    func consecutiveMarkers() throws {
        let segments = [
            seg(0, start: 0, end: 3, text: MusicDetectionService.markerText),
            seg(1, start: 3, end: 6, text: MusicDetectionService.markerText),
        ]
        let sentences = TranscriptGrouping.groupIntoSentences(segments)
        #expect(sentences.count == 2)
    }

    // MARK: - annotateMusicSegments boundary preservation

    /// The old midpoint-only filter dropped real speech when its midpoint
    /// happened to land inside a music range — for example a host who starts
    /// talking before the intro music tag fully ends. The new overlap-ratio
    /// filter keeps speech whose majority is outside the music range.
    @Test("Speech crossing a music boundary survives annotation")
    func speechCrossingMusicBoundarySurvives() {
        let speech = [
            ChunkedTranscriptionService.ChunkSegment(
                startTime: 9.0, endTime: 13.0,
                text: "Welcome back to the show"
            )
        ]
        let musicRanges = [
            MusicDetectionService.TimeRange(start: 8.0, end: 11.0)
        ]
        // 2s of the 4s segment overlaps music → ratio 0.5, below 0.7 default.
        let result = ChunkedTranscriptionService.annotateMusicSegments(
            speechSegments: speech, musicRanges: musicRanges
        )
        #expect(result.map(\.text) == ["Welcome back to the show"])
    }

    /// Talking over a music bed used to be deleted and replaced by
    /// [♪ Music]. The line is kept now, only marked.
    @Test("Speech inside music is kept and marked, with no placeholder")
    func speechInsideMusicIsKeptAndMarked() {
        let speech = [
            ChunkedTranscriptionService.ChunkSegment(
                startTime: 10.0, endTime: 11.0, text: "今天來聊聊"
            )
        ]
        let musicRanges = [
            MusicDetectionService.TimeRange(start: 8.0, end: 15.0)
        ]
        let result = ChunkedTranscriptionService.annotateMusicSegments(
            speechSegments: speech, musicRanges: musicRanges
        )
        #expect(result.map(\.text) == ["♪ 今天來聊聊"])
    }

    @Test("Music lines group apart from speech and show without the mark")
    func musicLinesGroupApart() throws {
        let segments = [
            seg(0, start: 0, end: 1, text: "Hello"),
            seg(1, start: 1, end: 2, text: "♪ la la"),
            seg(2, start: 2, end: 3, text: "♪ la"),
            seg(3, start: 3, end: 4, text: "back"),
        ]
        let sentences = TranscriptGrouping.groupIntoSentences(segments)
        try #require(sentences.count == 3)
        #expect(sentences.map(\.isMusic) == [false, true, false])
        #expect(sentences[1].text == "la la la")
    }

    @Test("Hiding music drops marked lines and placeholders, keeps speech")
    func hidingMusic() {
        let segments = [
            seg(0, start: 0, end: 3, text: MusicDetectionService.markerText),
            seg(1, start: 3, end: 4, text: "Hello."),
            seg(2, start: 4, end: 5, text: "♪ la la"),
            seg(3, start: 5, end: 6, text: "Bye."),
        ]
        let sentences = TranscriptGrouping.groupIntoSentences(segments, hidingMusic: true)
        #expect(sentences.map(\.text) == ["Hello.", "Bye."])
    }

    /// A song whose classifier confidence dips mid-way arrives as two abutting
    /// ranges. The sentence grouper gives every marker its own line, so without
    /// coalescing the reader sees one song as two [♪ Music] blocks.
    @Test("Adjacent music ranges with no speech between them become one marker")
    func adjacentMusicRangesCoalesce() {
        let musicRanges = [
            MusicDetectionService.TimeRange(start: 480, end: 573),
            MusicDetectionService.TimeRange(start: 573, end: 655),
        ]
        let result = ChunkedTranscriptionService.annotateMusicSegments(
            speechSegments: [], musicRanges: musicRanges
        )
        let markers = result.filter { $0.text == MusicDetectionService.markerText }
        #expect(markers.count == 1)
        #expect(markers.first?.startTime == 480)
        #expect(markers.first?.endTime == 655)
    }

    @Test("Speech between two music ranges keeps them separate")
    func speechBetweenMusicRangesPreventsMerge() {
        let speech = [
            ChunkedTranscriptionService.ChunkSegment(
                startTime: 575, endTime: 600, text: "That was our theme"
            )
        ]
        let musicRanges = [
            MusicDetectionService.TimeRange(start: 480, end: 573),
            MusicDetectionService.TimeRange(start: 605, end: 655),
        ]
        let result = ChunkedTranscriptionService.annotateMusicSegments(
            speechSegments: speech, musicRanges: musicRanges
        )
        let markers = result.filter { $0.text == MusicDetectionService.markerText }
        #expect(markers.count == 2)
    }

    /// Two songs either side of a long silence are not one passage, even with
    /// nothing said between them.
    @Test("A gap longer than the cap keeps music ranges separate")
    func longSilentGapPreventsMerge() {
        let musicRanges = [
            MusicDetectionService.TimeRange(start: 0, end: 60),
            MusicDetectionService.TimeRange(start: 200, end: 260),
        ]
        let result = ChunkedTranscriptionService.annotateMusicSegments(
            speechSegments: [], musicRanges: musicRanges
        )
        let markers = result.filter { $0.text == MusicDetectionService.markerText }
        #expect(markers.count == 2)
    }

    @Test("Empty music ranges leaves speech segments untouched")
    func emptyMusicRangesPassthrough() {
        let speech = [
            ChunkedTranscriptionService.ChunkSegment(
                startTime: 0, endTime: 1, text: "Hello"
            )
        ]
        let result = ChunkedTranscriptionService.annotateMusicSegments(
            speechSegments: speech, musicRanges: []
        )
        #expect(result.count == 1)
        #expect(result[0].text == "Hello")
    }

    // MARK: - Chunked merge dedup

    private func makeChunk(
        index: Int, start: TimeInterval, end: TimeInterval
    ) -> ChunkedTranscriptionService.AudioChunk {
        ChunkedTranscriptionService.AudioChunk(
            index: index,
            fileURL: URL(fileURLWithPath: "/tmp/chunk_\(index).m4a"),
            startTime: start,
            endTime: end
        )
    }

    private func makeChunkSeg(
        _ start: TimeInterval, _ end: TimeInterval, _ text: String
    ) -> ChunkedTranscriptionService.ChunkSegment {
        ChunkedTranscriptionService.ChunkSegment(
            startTime: start, endTime: end, text: text
        )
    }

    // MARK: - Chunk seams
    // Two chunks of 300 s overlapping by 2 s, so the cut is at 299 s. Times
    // below are relative to their chunk, as the recognizer reports them.

    @Test("A sentence running across the seam is neither lost nor repeated")
    func seamKeepsEveryWordOnce() {
        // The later chunk times each shared word a little differently.
        let text = merged(
            [("one ", 297, 298), ("two ", 298.1, 298.6), ("three ", 298.7, 299.2),
             ("four ", 299.25, 299.7), ("fi", 299.8, 300)],
            [("two ", 0.15, 0.65), ("three ", 0.8, 1.3), ("four ", 1.2, 1.65), ("five ", 1.8, 2.3),
             ("six", 2.4, 3)])
        #expect(text == "one two three four five six")
    }

    @Test("A word both chunks put just past the cut is not dropped")
    func seamToleratesTimingJitter() {
        // Earlier chunk: midpoint 299.05, past the cut. Later chunk: 298.95.
        let text = merged(
            [("before ", 298, 298.8), ("seam ", 298.85, 299.25)],
            [("before ", 0, 0.8), ("seam ", 0.75, 1.15), ("after", 1.5, 2)])
        #expect(text == "before seam after")
    }

    @Test("A silent or empty later chunk leaves the earlier one whole")
    func seamWithEmptyNextChunk() {
        #expect(merged([("last ", 299, 299.4), ("words", 299.5, 300)], []) == "last words")
    }

    @Test("A chunk that heard nothing leaves the next one whole")
    func seamWithEmptyPreviousChunk() {
        #expect(merged([], [("first ", 0.2, 0.6), ("words", 0.7, 1.2)]) == "first words")
    }

    private func merged(
        _ first: [(String, Double, Double)], _ second: [(String, Double, Double)]
    ) -> String {
        func transcript(_ words: [(String, Double, Double)]) -> AttributedString {
            words.reduce(into: AttributedString()) { result, word in
                var piece = AttributedString(word.0)
                piece.audioTimeRange = CMTimeRange(
                    start: CMTime(seconds: word.1, preferredTimescale: 1000),
                    end: CMTime(seconds: word.2, preferredTimescale: 1000))
                result += piece
            }
        }
        let segments = ChunkedTranscriptionService.mergeChunkTranscripts(
            [transcript(first), transcript(second)],
            chunks: [makeChunk(index: 0, start: 0, end: 300), makeChunk(index: 1, start: 298, end: 598)],
            isCJK: false, maxSegmentLength: 200)
        return CJKTextUtils.joinTexts(segments.map(\.text))
    }
}
