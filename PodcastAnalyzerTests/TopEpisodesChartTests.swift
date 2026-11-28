//
//  TopEpisodesChartTests.swift
//  PodcastAnalyzerTests
//
//  Apple's episode chart carries no audio; each entry is resolved through its
//  show, whose id is read out of the chart link.
//

import Testing
@testable import PodcastAnalyzer

@Suite("Top episodes chart")
struct TopEpisodesChartTests {

    @Test("The show id comes from the chart link, not the episode's own id")
    func readsShowID() {
        let url = "https://podcasts.apple.com/tw/podcast/ep717/id1500839292?i=1000803937176"
        #expect(ApplePodcastService.showID(fromEpisodeURL: url) == 1500839292)
    }

    @Test("A link without a show id resolves to nothing")
    func missingShowID() {
        #expect(ApplePodcastService.showID(fromEpisodeURL: "https://podcasts.apple.com/tw/podcast/ep717") == nil)
    }
}
