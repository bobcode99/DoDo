import Testing

@testable import PodcastAnalyzer

@MainActor
@Suite("Timestamped share link")
struct TimestampedLinkTests {
  @Test("The time fits the kind of link", arguments: [
    ("https://podcasts.apple.com/tw/podcast/x/id1?i=2", 90, "https://podcasts.apple.com/tw/podcast/x/id1?i=2&t=90"),
    ("https://podcasts.apple.com/tw/podcast/x/id1", 90, "https://podcasts.apple.com/tw/podcast/x/id1?t=90"),
    (nil, 90, "https://cdn.example.com/ep.mp3#t=90"),
    (nil, 0, "https://cdn.example.com/ep.mp3"),
  ] as [(String?, Int, String)])
  func link(appleURL: String?, seconds: Int, expected: String) {
    let link = EpisodeDetailViewModel.timestampedLink(
      appleURL: appleURL, audioURL: "https://cdn.example.com/ep.mp3", seconds: seconds)
    #expect(link == expected)
  }
}
