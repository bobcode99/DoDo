//
//  SubtitleSettingsTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite("Subtitle settings")
struct SubtitleSettingsTests {

  @Test("Every saved setting survives the next launch")
  func settingsSurviveRelaunch() throws {
    let suite = "SubtitleSettingsTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let first = SubtitleSettingsManager(defaults: defaults)
    first.displayMode = .dualOriginalFirst
    first.targetLanguage = .japanese
    first.autoTranslateOnLoad = true
    first.translationQuality = .natural
    first.autoDownloadTranscripts = false
    first.autoGenerateTranscripts = true
    first.enableMusicDetection = false
    first.musicDetectionSensitivity = .high
    first.hideMusicSections = true
    first.splitLongAudio = false

    // Twice: the first load must not overwrite what the second one reads.
    _ = SubtitleSettingsManager(defaults: defaults)
    let second = SubtitleSettingsManager(defaults: defaults)

    #expect(second.displayMode == .dualOriginalFirst)
    #expect(second.targetLanguage == .japanese)
    #expect(second.autoTranslateOnLoad)
    #expect(second.translationQuality == .natural)
    #expect(second.autoDownloadTranscripts == false)
    #expect(second.autoGenerateTranscripts)
    #expect(second.enableMusicDetection == false)
    #expect(second.musicDetectionSensitivity == .high)
    #expect(second.hideMusicSections)
    #expect(second.splitLongAudio == false)
  }
}
