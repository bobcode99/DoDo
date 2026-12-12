//
//  NotificationSummaryTests.swift
//  PodcastAnalyzerTests
//
//  The expanded new-episode notification shows the feed's episode description,
//  which arrives as HTML. Stripping it has to survive tags, entities and long
//  show notes without leaking markup into the banner.
//

import Foundation
import Testing
@testable import PodcastAnalyzer

@MainActor
struct NotificationSummaryTests {
  @Test func stripsTagsAndEntities() {
    let raw = "<p>Guest &amp; host talk <b>shop</b>.</p>\n<a href=\"x\">Links</a>"
    #expect(BackgroundSyncManager.plainSummary(raw) == "Guest & host talk shop. Links")
  }

  @Test func decodesPunctuationAndNumericEntities() {
    let raw = "<p>We&rsquo;ve talked &ndash; a lot.</p><p>&#x6848;&#8230; See &#xD800; &#1;more&#10;</p>"
    #expect(BackgroundSyncManager.plainSummary(raw)
      == "We\u{2019}ve talked \u{2013} a lot. \u{6848}\u{2026} See &#xD800; more")
  }

  @Test func inlineMarkupLeavesNoGap() {
    let raw = "<p>\u{91CD}<b>\u{9EDE}</b>\u{6574}\u{7406}</p><blockquote>H<STRONG>i</STRONG></blockquote>"
    #expect(BackgroundSyncManager.plainSummary(raw) == "\u{91CD}\u{9EDE}\u{6574}\u{7406} Hi")
  }

  @Test func returnsNilForEmptyOrMarkupOnly() {
    #expect(BackgroundSyncManager.plainSummary(nil) == nil)
    #expect(BackgroundSyncManager.plainSummary("<br/><p> </p>") == nil)
  }

  @Test func truncatesWithEllipsis() {
    let summary = BackgroundSyncManager.plainSummary(String(repeating: "a", count: 600))
    #expect(summary?.count == 401)
    #expect(summary?.hasSuffix("\u{2026}") == true)
  }
}
