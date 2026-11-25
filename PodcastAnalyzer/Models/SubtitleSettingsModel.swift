//
//  SubtitleSettingsModel.swift
//  PodcastAnalyzer
//
//  Settings for subtitle display and translation
//

import Foundation

// MARK: - Display Mode

/// How subtitles are displayed during playback
enum SubtitleDisplayMode: String, CaseIterable, Codable, Sendable {
  case originalOnly = "original_only"
  case translatedOnly = "translated_only"
  case dualOriginalFirst = "dual_original_first"
  case dualTranslatedFirst = "dual_translated_first"

  var displayName: String {
    switch self {
    case .originalOnly: return "Original Only"
    case .translatedOnly: return "Translated Only"
    case .dualOriginalFirst: return "Dual (Original First)"
    case .dualTranslatedFirst: return "Dual (Translated First)"
    }
  }

  var icon: String {
    switch self {
    case .originalOnly: return "text.bubble"
    case .translatedOnly: return "globe"
    case .dualOriginalFirst: return "text.bubble.fill"
    case .dualTranslatedFirst: return "globe.badge.chevron.backward"
    }
  }

  var description: String {
    switch self {
    case .originalOnly: return "Show only the original transcript"
    case .translatedOnly: return "Show only the translated text"
    case .dualOriginalFirst: return "Show original text with translation below"
    case .dualTranslatedFirst: return "Show translation with original text below"
    }
  }

  /// Whether this mode requires translation to be available
  var requiresTranslation: Bool {
    switch self {
    case .originalOnly: return false
    case .translatedOnly, .dualOriginalFirst, .dualTranslatedFirst: return true
    }
  }
}

// MARK: - Target Language

/// Available target languages for translation
enum TranslationTargetLanguage: String, CaseIterable, Codable, Sendable {
  case deviceLanguage = "device"
  case english = "en"
  case traditionalChinese = "zh-Hant"
  case simplifiedChinese = "zh-Hans"
  case japanese = "ja"
  case korean = "ko"
  case spanish = "es"
  case french = "fr"
  case german = "de"
  case portuguese = "pt"
  case italian = "it"
  case russian = "ru"
  case arabic = "ar"
  case hindi = "hi"
  case thai = "th"
  case vietnamese = "vi"

  var displayName: String {
    switch self {
    case .deviceLanguage: return String.appLocalized("Device Language")
    case .english: return String.appLocalized("English")
    case .traditionalChinese: return String.appLocalized("Traditional Chinese")
    case .simplifiedChinese: return String.appLocalized("Simplified Chinese")
    case .japanese: return String.appLocalized("Japanese")
    case .korean: return String.appLocalized("Korean")
    case .spanish: return String.appLocalized("Spanish")
    case .french: return String.appLocalized("French")
    case .german: return String.appLocalized("German")
    case .portuguese: return String.appLocalized("Portuguese")
    case .italian: return String.appLocalized("Italian")
    case .russian: return String.appLocalized("Russian")
    case .arabic: return String.appLocalized("Arabic")
    case .hindi: return String.appLocalized("Hindi")
    case .thai: return String.appLocalized("Thai")
    case .vietnamese: return String.appLocalized("Vietnamese")
    }
  }

  /// Returns the Locale.Language for Translation framework
  var localeLanguage: Locale.Language? {
    switch self {
    case .deviceLanguage:
      guard let preferred = Locale.preferredLanguages.first else { return nil }
      return Locale.Language(identifier: preferred)
    default:
      return Locale.Language(identifier: rawValue)
    }
  }

  /// True when translating into this language from `source` would change
  /// nothing — e.g. the device language is the transcript's own language.
  func isSameLanguage(as source: Locale.Language?) -> Bool {
    guard let source, let target = localeLanguage else { return false }
    // Language and script, not region: `isEquivalent(to:)` compares maximal
    // identifiers, so an English device in Taiwan ("en-TW" → en-Latn-TW)
    // never matched an English transcript ("en" → en-Latn-US).
    let full = Locale.Language(identifier: target.maximalIdentifier)
    let fullSource = Locale.Language(identifier: source.maximalIdentifier)
    return full.languageCode == fullSource.languageCode && full.script == fullSource.script
  }

  /// Short abbreviated name for compact display (e.g., badge)
  var shortName: String {
    switch self {
    case .deviceLanguage: return "Auto"
    case .english: return "EN"
    case .traditionalChinese: return "繁中"
    case .simplifiedChinese: return "简中"
    case .japanese: return "日本"
    case .korean: return "한국"
    case .spanish: return "ES"
    case .french: return "FR"
    case .german: return "DE"
    case .portuguese: return "PT"
    case .italian: return "IT"
    case .russian: return "RU"
    case .arabic: return "AR"
    case .hindi: return "HI"
    case .thai: return "TH"
    case .vietnamese: return "VI"
    }
  }

  /// Returns the language identifier string
  var languageIdentifier: String {
    switch self {
    case .deviceLanguage:
      return Locale.preferredLanguages.first ?? "en"
    default:
      return rawValue
    }
  }
}

// MARK: - Music Detection Sensitivity

/// Confidence threshold preset for the SoundAnalysis music classifier.
/// Lower thresholds catch more music (including faint background beds) but
/// risk flagging speech-with-music as music; higher thresholds only mark
/// clearly musical passages.
/// Which translation models transcripts use. Fast is the default: Natural's
/// Apple Intelligence models read better but take far longer on a transcript
/// of thousands of lines.
enum TranslationQuality: String, CaseIterable, Sendable {
  /// Traditional on-device models (`.lowLatency`).
  case fast
  /// Apple Intelligence models where available (`.highFidelity`).
  case natural
}

enum MusicDetectionSensitivity: String, CaseIterable, Codable, Sendable {
  case low
  case medium
  case high

  /// The confidence cutoff passed to `MusicDetectionService.detectMusicRanges`.
  var minimumConfidence: Double {
    switch self {
    case .low: return 0.4
    case .medium: return 0.6
    case .high: return 0.8
    }
  }

  var displayName: String {
    switch self {
    case .low: return "Low"
    case .medium: return "Medium"
    case .high: return "High"
    }
  }
}

// MARK: - Settings Manager

/// Manages subtitle display and translation preferences
@MainActor
@Observable
final class SubtitleSettingsManager {
  static let shared = SubtitleSettingsManager()

  /// How subtitles are displayed
  var displayMode: SubtitleDisplayMode = .originalOnly {
    didSet { saveSettings() }
  }

  /// Target language for translation
  var targetLanguage: TranslationTargetLanguage = .deviceLanguage {
    didSet { saveSettings() }
  }

  /// Automatically translate transcripts when loaded
  var autoTranslateOnLoad: Bool = false {
    didSet { saveSettings() }
  }

  var translationQuality: TranslationQuality = .fast {
    didSet { saveSettings() }
  }

  /// Automatically download transcripts when episode is downloaded (if available in RSS)
  var autoDownloadTranscripts: Bool = true {
    didSet { saveSettings() }
  }

  /// Automatically generate transcripts for downloaded episodes
  var autoGenerateTranscripts: Bool = false {
    didSet { saveSettings() }
  }

  /// Run the SoundAnalysis music classifier during chunked Apple Speech
  /// transcription and mark lines inside music with "♪ ".
  /// Default on; users with voice-over-heavy content can disable when the
  /// classifier mis-flags speech as music.
  var enableMusicDetection: Bool = true {
    didSet { saveSettings() }
  }

  /// Confidence threshold preset for the music classifier. Higher = stricter
  /// (fewer false positives on speech-with-music); lower = more aggressive
  /// (catches faint intro/outro music).
  var musicDetectionSensitivity: MusicDetectionSensitivity = .medium {
    didSet { saveSettings() }
  }

  /// Leave lines marked as music (and `[♪ Music]` placeholders) out of the
  /// transcript view. Display only; the stored transcript keeps them.
  var hideMusicSections: Bool = false {
    didSet { saveSettings() }
  }

  /// Split long audio into parallel parts for Apple Speech transcription.
  /// On (default): faster on multi-core, but the audio is processed in chunks.
  /// Off: one single-pass transcription end-to-end — slower, no chunk seams.
  var splitLongAudio: Bool = true {
    didSet { saveSettings() }
  }

  // MARK: - UserDefaults Keys

  private enum Keys {
    static let displayMode = "subtitle_display_mode"
    static let targetLanguage = "subtitle_target_language"
    static let autoTranslate = "subtitle_auto_translate"
    static let translationQuality = "subtitle_translation_quality"
    static let autoDownloadTranscripts = "subtitle_auto_download_transcripts"
    static let autoGenerateTranscripts = "subtitle_auto_generate_transcripts"
    static let enableMusicDetection = "subtitle_enable_music_detection"
    static let musicDetectionSensitivity = "subtitle_music_detection_sensitivity"
    static let hideMusicSections = "subtitle_hide_music_sections"
    static let splitLongAudio = "subtitle_split_long_audio"
  }

  // MARK: - Initialization

  private init() {
    loadSettings()
  }

  // MARK: - Persistence

  private func loadSettings() {
    let defaults = UserDefaults.standard

    if let modeString = defaults.string(forKey: Keys.displayMode),
       let mode = SubtitleDisplayMode(rawValue: modeString) {
      displayMode = mode
    }

    if let langString = defaults.string(forKey: Keys.targetLanguage),
       let lang = TranslationTargetLanguage(rawValue: langString) {
      targetLanguage = lang
    }

    autoTranslateOnLoad = defaults.bool(forKey: Keys.autoTranslate)

    if let raw = defaults.string(forKey: Keys.translationQuality),
       let quality = TranslationQuality(rawValue: raw) {
      translationQuality = quality
    }

    // Default to true for auto-download if not set
    if defaults.object(forKey: Keys.autoDownloadTranscripts) == nil {
      autoDownloadTranscripts = true
    } else {
      autoDownloadTranscripts = defaults.bool(forKey: Keys.autoDownloadTranscripts)
    }

    if defaults.object(forKey: Keys.autoGenerateTranscripts) != nil {
      autoGenerateTranscripts = defaults.bool(forKey: Keys.autoGenerateTranscripts)
    }

    // Default to true if not previously set.
    if defaults.object(forKey: Keys.enableMusicDetection) != nil {
      enableMusicDetection = defaults.bool(forKey: Keys.enableMusicDetection)
    }

    if let raw = defaults.string(forKey: Keys.musicDetectionSensitivity),
       let value = MusicDetectionSensitivity(rawValue: raw) {
      musicDetectionSensitivity = value
    }

    hideMusicSections = defaults.bool(forKey: Keys.hideMusicSections)

    // Default to true if not previously set.
    if defaults.object(forKey: Keys.splitLongAudio) != nil {
      splitLongAudio = defaults.bool(forKey: Keys.splitLongAudio)
    }
  }

  private func saveSettings() {
    let defaults = UserDefaults.standard
    defaults.set(displayMode.rawValue, forKey: Keys.displayMode)
    defaults.set(targetLanguage.rawValue, forKey: Keys.targetLanguage)
    defaults.set(autoTranslateOnLoad, forKey: Keys.autoTranslate)
    defaults.set(translationQuality.rawValue, forKey: Keys.translationQuality)
    defaults.set(autoDownloadTranscripts, forKey: Keys.autoDownloadTranscripts)
    defaults.set(autoGenerateTranscripts, forKey: Keys.autoGenerateTranscripts)
    defaults.set(enableMusicDetection, forKey: Keys.enableMusicDetection)
    defaults.set(musicDetectionSensitivity.rawValue, forKey: Keys.musicDetectionSensitivity)
    defaults.set(hideMusicSections, forKey: Keys.hideMusicSections)
    defaults.set(splitLongAudio, forKey: Keys.splitLongAudio)
  }

  /// Whether dual subtitle mode is enabled
  var isDualMode: Bool {
    displayMode == .dualOriginalFirst || displayMode == .dualTranslatedFirst
  }

  /// Whether translation is needed for current display mode
  var needsTranslation: Bool {
    displayMode.requiresTranslation
  }
}
