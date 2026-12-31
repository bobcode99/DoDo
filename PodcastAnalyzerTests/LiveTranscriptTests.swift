import Foundation
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Live transcript")
struct LiveTranscriptTests {
  private func line(_ start: Double, _ end: Double, _ text: String, draft: Bool = false) -> LiveLine {
    LiveLine(start: start, end: end, text: text, isDraft: draft)
  }

  @Test("Settled text takes the place of its drafts")
  func settling() {
    var lines = LiveLines()
    lines.begin(at: 0)
    // Else a pass that failed before its first line is never tried again while paused.
    #expect(!lines.covers(0))
    lines.add([line(0, 1, "wel", draft: true)], settledTo: nil)
    lines.add([line(0, 2, "welcome", draft: true)], settledTo: nil)
    #expect(lines.lines.map(\.text) == ["welcome"])
    #expect(!lines.covers(1))

    lines.add([line(0, 2, "Welcome back.")], settledTo: 2)
    lines.add([line(2, 3, "to", draft: true)], settledTo: nil)
    #expect(lines.lines.map(\.text) == ["Welcome back.", "to"])
    #expect(lines.covers(1))
    #expect(!lines.covers(2.5))
  }

  @Test("A jump back keeps what was written and says what is missing")
  func jumpingBack() {
    var lines = LiveLines()
    lines.begin(at: 100)
    lines.add([line(100, 104, "later")], settledTo: 104)
    lines.add([line(104, 106, "unfinished", draft: true)], settledTo: nil)
    #expect(!lines.covers(10))

    lines.begin(at: 10)
    lines.add([line(10, 12, "earlier")], settledTo: 12)
    #expect(lines.lines.map(\.text) == ["earlier", "later"])
    #expect(lines.covers(11) && lines.covers(103))
    #expect(!lines.covers(50))
  }

  @Test("Music at the end counts as written")
  func end() {
    var lines = LiveLines()
    lines.begin(at: 50)
    lines.add([line(50, 55, "bye")], settledTo: 55)
    lines.reachedEnd()
    #expect(lines.covers(400))
  }

  @Test("A show without a feed language is judged by its own words")
  func language() {
    func episode(_ title: String, notes: String? = nil) -> PlaybackEpisode {
      PlaybackEpisode(
        id: "1", title: title, podcastTitle: "", audioURL: "https://example.com/a.mp3", episodeDescription: notes)
    }
    #expect(LiveTranscriber.language("ja", of: episode("The news today")) == "ja")
    #expect(LiveTranscriber.language("", of: episode("What the markets did this week")) == "en")
    let chinese = LiveTranscriber.language("", of: episode("為什麼大家都在討論今年的房價"))
    #expect(TranscriptLocaleResolver.locale(fromPodcastLanguage: chinese).identifier == "zh_TW")

    let notes = String(
      repeating: #"<p>訂閱 <a href="https://example.com/watch/channel?utm_source=podcast&amp;utm_medium=notes">連結</a></p>"#,
      count: 10)
    #expect(LiveTranscriber.language("", of: episode("今年的房價", notes: notes)) == "zh-Hant")
  }
}
