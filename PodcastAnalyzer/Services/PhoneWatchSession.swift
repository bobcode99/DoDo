//
//  PhoneWatchSession.swift
//  PodcastAnalyzer
//
//  The phone end of the watch link: pushes now-playing state out, applies
//  transport commands coming back.
//
//  Scoped to iOS — WatchConnectivity does not exist on macOS, and a Mac has no
//  paired watch to talk to. Everything durable (subscriptions, progress, Up
//  Next) syncs through CloudKit instead, so nothing here is load-bearing for
//  correctness; losing the link costs the watch a live scrubber, not data.
//

#if os(iOS)

import Foundation
import Observation
import OSLog
import SwiftData
import WatchConnectivity

private nonisolated let logger = Logger(subsystem: "com.podcast.analyzer", category: "WatchSession")

@MainActor
@Observable
final class PhoneWatchSession: NSObject {
  static let shared = PhoneWatchSession()

  private(set) var library = WatchLibrarySnapshot()
  private(set) var watchDownloadedIDs: Set<String> = []
  private(set) var isPaired = false
  private(set) var isWatchAppInstalled = false

  /// Last payload actually sent, so identical state is not pushed twice.
  /// `updateApplicationContext` replaces rather than queues, but each call
  /// still wakes the watch.
  @ObservationIgnored private var lastSentSnapshot: WidgetPlaybackData?

  /// Encoded Up Next, re-sent with every context: `updateApplicationContext`
  /// replaces the whole dictionary, so a now-playing push without it would
  /// wipe the watch's list.
  @ObservationIgnored private var upNextPayload: Data?
  @ObservationIgnored private var libraryPayload: Data?

  @ObservationIgnored private var context: ModelContext?
  @ObservationIgnored private var syncObserver: NSObjectProtocol?

  /// How many Up Next rows the watch gets. Contexts are capped at ~64 KB and a
  /// wrist list past this is never scrolled.
  nonisolated static let upNextLimit = 20

  private override init() {
    super.init()
  }

  func activate() {
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    session.delegate = self
    session.activate()
  }

  func setModelContainer(_ container: ModelContainer) {
    guard context == nil else { return }
    context = container.mainContext
    syncObserver = NotificationCenter.default.addObserver(
      forName: .podcastSyncCompleted, object: nil, queue: .main
    ) { _ in
      Task { @MainActor in PhoneWatchSession.shared.refreshLibrary() }
    }
  }

  func refreshLibrary() {
    guard let context, isWatchAppInstalled else { return }
    applyPendingEpisodeCounts()
    var snapshot = WatchLibraryBuilder.snapshot(
      context: context, upNext: AudioManager.shared.upNextEpisodes)
    // Shown as chosen until the phone has the show, so the watch's picker
    // doesn't snap back to Off.
    snapshot.showEpisodeCounts.merge(pendingEpisodeCounts) { current, _ in current }
    snapshot = WatchLibraryBuilder.fitted(snapshot)
    library = snapshot
    guard let encoded = try? JSONEncoder().encode(snapshot), encoded != libraryPayload else { return }
    libraryPayload = encoded
    pushCurrentState()
  }

  // MARK: - Push

  func push(_ data: WidgetPlaybackData, force: Bool = false) {
    guard WCSession.isSupported() else { return }
    let session = WCSession.default
    // Paired but the watch app not installed is the common case; pushing then
    // fails on every playback tick (the snapshot is only recorded on success).
    guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }

    // Position moves constantly; the watch redraws its own clock between
    // pushes, so only send when something it cannot infer has changed.
    if !force, let last = lastSentSnapshot,
      last.episodeTitle == data.episodeTitle,
      last.isPlaying == data.isPlaying,
      abs(last.currentTime - data.currentTime) < 5
    {
      return
    }

    guard let encoded = try? JSONEncoder().encode(data) else { return }
    var context: [String: Any] = [WatchMessageKey.nowPlaying: encoded]
    if let upNextPayload { context[WatchMessageKey.upNext] = upNextPayload }
    if let libraryPayload { context[WatchMessageKey.library] = libraryPayload }
    do {
      try session.updateApplicationContext(context)
      lastSentSnapshot = data
    } catch {
      logger.error("Context push failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Sends Up Next when it differs from what the watch already has.
  func pushUpNext(_ episodes: [PlaybackEpisode]) {
    guard let encoded = try? JSONEncoder().encode(Self.watchUpNext(episodes)),
      encoded != upNextPayload
    else { return }
    upNextPayload = encoded
    pushCurrentState()
  }

  /// What goes over the wire: the first `upNextLimit`, minus show notes, which
  /// are most of each episode's bytes and never shown on the wrist.
  nonisolated static func watchUpNext(_ episodes: [PlaybackEpisode]) -> [PlaybackEpisode] {
    WatchLibraryBuilder.fitted(
      episodes.prefix(upNextLimit).map {
        var episode = $0
        episode.episodeDescription = nil
        return episode
      })
  }

  /// Current state whether or not anything is playing, so a watch that has
  /// never received a context gets one. `currentEpisode` is nil on a cold app,
  /// and an empty snapshot is still more useful to the watch than silence.
  func pushCurrentState() {
    let manager = AudioManager.shared
    let episode = manager.currentEpisode
    push(
      WidgetPlaybackData(
        episodeTitle: episode?.title ?? "",
        podcastTitle: episode?.podcastTitle ?? "",
        imageURL: episode?.imageURL,
        audioURL: episode?.audioURL,
        currentTime: manager.currentTime,
        duration: manager.duration,
        // A song is nothing the watch can show.
        isPlaying: manager.isPlaying && episode != nil,
        lastUpdated: Date(),
        positionDate: manager.pausedPositionDate
      ),
      force: true
    )
  }

  // MARK: - Receive

  private var stored: (id: String, date: Date, sentences: [TranscriptSentence])?

  private func apply(_ command: WatchCommand) {
    let manager = AudioManager.shared
    switch command {
    case .togglePlayPause:
      if manager.isPlaying { manager.pause() } else { manager.resume() }
    case .skipForward:
      manager.skipForward()
    case .skipBackward:
      manager.skipBackward()
    case .seek(let time):
      manager.seek(to: time)
    case .setRate(let rate):
      manager.setPlaybackRate(rate)
    case .play(let episode, let time):
      manager.play(episode: episode, audioURL: episode.audioURL, startTime: time, imageURL: episode.imageURL)
    case .requestNowPlaying:
      pushCurrentState()
    case .setSaved(let episode, let saved):
      setSaved(episode, saved)
      refreshLibrary()
    case .setWatchEpisodeCount(let rssUrl, let count):
      // A show subscribed on the watch reaches the phone through CloudKit and
      // a feed fetch; until then there is no model to hold the count.
      pendingEpisodeCounts[rssUrl] = count
      refreshLibrary()
    case .unsubscribe(let rssUrl):
      pendingEpisodeCounts[rssUrl] = nil
      podcast(rssUrl: rssUrl)?.setSubscribed(false)
      context?.saveOrLog()
      refreshLibrary()
    case .transcript:
      break  // Answered in the reply.
    }
  }

  /// Without a stored transcript the phone writes the lines of what it is
  /// playing for as long as the watch keeps asking.
  private func transcript(podcastTitle: String, episodeTitle: String, at watchTime: TimeInterval?) -> WatchTranscript {
    let manager = AudioManager.shared
    var answer = WatchTranscript(
      phoneTime: manager.currentTime, phoneRate: manager.isPlaying ? Double(manager.playbackRate) : 0)
    var sentences: [TranscriptSentence] = []
    if let stored = storedSentences(podcastTitle: podcastTitle, episodeTitle: episodeTitle) {
      sentences = stored
    } else if watchTime == nil, let episode = manager.currentEpisode,
      episode.title == episodeTitle, episode.podcastTitle == podcastTitle
    {
      let shows = FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.title == podcastTitle })
      var file: URL?
      if case .downloaded(let path) = DownloadManager.shared.getDownloadState(
        episodeTitle: episodeTitle, podcastTitle: podcastTitle)
      {
        file = URL(filePath: path)
      }
      LiveTranscriber.shared.keepWriting(
        episode, language: (try? context?.fetch(shows))?.first?.feedLanguage ?? "", localFile: file)
      sentences = LiveTranscriber.shared.sentences
      answer.state = switch LiveTranscriber.shared.status {
      case .listening: .ready
      case .downloadingModel: .gettingLanguage
      case .failed, .noLanguageModel, .needsWiFi: .failed
      case .notAllowed: .notAllowed
      }
    } else {
      answer.state = .noTranscript
    }
    let time = watchTime ?? manager.currentTime
    answer.lines = sentences
      .filter { $0.endTime > time - 30 && $0.startTime < time + 120 }
      .map { .init(start: $0.startTime, text: $0.isMusicMarker ? "♪" : $0.text) }
    return answer
  }

  /// The watch asks every few seconds, and a long transcript is slow to read.
  private func storedSentences(podcastTitle: String, episodeTitle: String) -> [TranscriptSentence]? {
    let store = TranscriptStore.shared
    guard let date = store.generatedAt(episodeTitle: episodeTitle, podcastTitle: podcastTitle) else { return nil }
    let id = EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: episodeTitle)
    if let stored, stored.id == id, stored.date == date { return stored.sentences }
    guard let segments = store.loadSegments(episodeTitle: episodeTitle, podcastTitle: podcastTitle) else { return nil }
    let sentences = TranscriptGrouping.groupIntoSentences(segments)
    stored = (id, date, sentences)
    return sentences
  }

  private static let pendingEpisodeCountsKey = "watchPendingEpisodeCounts"

  private var pendingEpisodeCounts: [String: Int] {
    get { UserDefaults.standard.dictionary(forKey: Self.pendingEpisodeCountsKey) as? [String: Int] ?? [:] }
    set { UserDefaults.standard.set(newValue, forKey: Self.pendingEpisodeCountsKey) }
  }

  private func applyPendingEpisodeCounts() {
    var pending = pendingEpisodeCounts
    guard !pending.isEmpty else { return }
    for (rssUrl, count) in pending {
      guard let podcast = podcast(rssUrl: rssUrl) else { continue }
      podcast.watchEpisodeCount = count
      pending[rssUrl] = nil
    }
    pendingEpisodeCounts = pending
    context?.saveOrLog()
  }

  private func podcast(rssUrl: String) -> PodcastInfoModel? {
    try? context?.fetch(
      FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.rssUrl == rssUrl && $0.isSubscribed })
    ).first
  }

  private func setSaved(_ episode: PlaybackEpisode, _ saved: Bool) {
    guard let context else { return }
    let model = LibraryEpisodeActions.storedModel(
      title: episode.title, podcastTitle: episode.podcastTitle, audioURL: episode.audioURL,
      imageURL: episode.imageURL, pubDate: episode.pubDate, in: context)
    LibraryEpisodeActions.setStarred(saved, on: model)
  }

  private func applyWatchStatus(_ status: WatchStatus) {
    watchDownloadedIDs = Set(status.downloadedIDs)
  }

}

/// Decoded off the main actor so only the `Sendable` result crosses the hop —
/// a `[String: Any]` cannot cross one at all.
private nonisolated func decodeCommand(from message: [String: Any]) -> WatchCommand? {
  guard let data = message[WatchMessageKey.command] as? Data else { return nil }
  return try? JSONDecoder().decode(WatchCommand.self, from: data)
}

private nonisolated func decodeWatchStatus(from context: [String: Any]) -> WatchStatus? {
  guard let data = context[WatchMessageKey.watchStatus] as? Data else { return nil }
  return try? JSONDecoder().decode(WatchStatus.self, from: data)
}

extension PhoneWatchSession: WCSessionDelegate {
  nonisolated func session(
    _ session: WCSession,
    activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?
  ) {
    if let error {
      logger.error("Activation failed: \(error.localizedDescription, privacy: .public)")
      return
    }
    let paired = activationState == .activated && session.isPaired
    let installed = paired && session.isWatchAppInstalled
    let status = decodeWatchStatus(from: session.receivedApplicationContext)
    // Seed the watch immediately rather than waiting for the next playback
    // change, which may never come.
    Task { @MainActor in
      self.isPaired = paired
      self.isWatchAppInstalled = installed
      if let status { self.applyWatchStatus(status) }
      self.refreshLibrary()
      self.pushCurrentState()
    }
  }

  nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
    guard let status = decodeWatchStatus(from: context) else { return }
    Task { @MainActor in self.applyWatchStatus(status) }
  }

  nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
    guard let command = decodeCommand(from: message) else { return }
    Task { @MainActor in self.apply(command) }
  }

  /// A hand-off waits on this reply, so the watch stops only once the phone has the command.
  nonisolated func session(
    _ session: WCSession, didReceiveMessage message: [String: Any],
    replyHandler: @escaping ([String: Any]) -> Void
  ) {
    guard let command = decodeCommand(from: message) else { return }
    if case .transcript(let podcastTitle, let episodeTitle, let time) = command {
      // Not marked Sendable, though WatchConnectivity takes the answer on any thread.
      nonisolated(unsafe) let reply = replyHandler
      Task { @MainActor in
        let answer = self.transcript(podcastTitle: podcastTitle, episodeTitle: episodeTitle, at: time)
        reply((try? JSONEncoder().encode(answer)).map { [WatchMessageKey.transcript: $0] } ?? [:])
      }
      return
    }
    Task { @MainActor in self.apply(command) }
    replyHandler([:])
  }

  nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
    guard let command = decodeCommand(from: userInfo) else { return }
    Task { @MainActor in self.apply(command) }
  }

  /// Pairing or watch-app install changed — seed a newly installed watch app.
  nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
    let paired = session.isPaired
    let installed = paired && session.isWatchAppInstalled
    Task { @MainActor in
      self.isPaired = paired
      self.isWatchAppInstalled = installed
      self.refreshLibrary()
      self.pushCurrentState()
    }
  }

  // Required on iOS: the pairing can change under us.
  nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

  nonisolated func sessionDidDeactivate(_ session: WCSession) {
    session.activate()
  }
}

#endif
