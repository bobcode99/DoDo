//
//  WhatsNewTests.swift
//  PodcastAnalyzerTests
//
//  Who sees the "What's New" sheet: people who update, once.
//

#if os(iOS)
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("What's New")
struct WhatsNewTests {
  @Test("Shown once after an update, never to someone new")
  func isDue() {
    let current = WhatsNewSheet.edition
    #expect(WhatsNewSheet.isDue(seenEdition: current - 1, hasCompletedOnboarding: true))
    #expect(!WhatsNewSheet.isDue(seenEdition: current, hasCompletedOnboarding: true))
    #expect(!WhatsNewSheet.isDue(seenEdition: 0, hasCompletedOnboarding: false))
  }
}
#endif
