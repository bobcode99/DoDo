//
//  PlaybackIntents.swift
//  PodcastAnalyzerWidget
//
//  Transport buttons for the Now Playing widget. The app target defines the
//  same AudioPlaybackIntents (WidgetResumePlaybackIntent.swift and
//  PodcastAppIntents.swift) and iOS runs those, in the app process, against
//  the real player. These copies only exist so the widget can build
//  Button(intent:).
//
//  They deliberately don't write an optimistic isPlaying: the app's pause()/
//  resume() write the real state and reload the timeline, and a guessed state
//  the app never confirms is how the button ended up showing the wrong icon.
//

import AppIntents

struct ResumePlaybackIntent: AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Resume Playback"
  static let description: IntentDescription = "Resumes podcast playback in the background"
  // Shortcuts already lists "Play My Podcast" and "Pause Podcast".
  static let isDiscoverable = false

  func perform() async throws -> some IntentResult { .result() }
}

struct PausePlaybackIntent: AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Pause Playback"
  static let description: IntentDescription = "Pauses podcast playback in the background"
  // Shortcuts already lists "Play My Podcast" and "Pause Podcast".
  static let isDiscoverable = false

  func perform() async throws -> some IntentResult { .result() }
}

struct SkipForwardIntent: AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Skip Forward"

  func perform() async throws -> some IntentResult { .result() }
}

struct SkipBackwardIntent: AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Skip Backward"

  func perform() async throws -> some IntentResult { .result() }
}
