//
//  SettingsRoute.swift
//  PodcastAnalyzer
//
//  Destinations pushed from SettingsView. Value-based so the NavigationStack
//  path binding sees every push, and so each screen is built when shown rather
//  than when its row renders.
//

enum SettingsRoute: Hashable {
  case playback
  case downloadsNotifications
  case transcriptsTranslation
  case appearance
  case layout
  case library
  case general
  case advanced

  case aiAnalysis
  case subscriptions
  case listeningStats
  case storage
  case autoDownloadShows
  case notifyShows
  case autoTranscription
  case transcriptContext
  #if os(iOS)
  case appleWatch
  #endif
  #if DEBUG
  case shortcutsDebug
  #endif
}
