//
//  DodoServer.swift
//  PodcastAnalyzer
//
//  The user's own DoDo Server: a computer that transcribes and analyzes new
//  episodes ahead of time. The app sends it a profile (which shows, how) and
//  collects results. The app works the same without one, so nothing here ever
//  interrupts: a server that is off only shows in its settings screen.
//

import CryptoKit
import Foundation
import OSLog
import Security
import SwiftData

#if os(iOS)
import UIKit
#endif

private let logger = Logger(subsystem: "com.podcast.analyzer", category: "DodoServer")

@MainActor
@Observable
final class DodoServer {
  static let shared = DodoServer(defaults: .standard, token: KeychainToken())

  /// `EpisodeAIAnalysis.provider` of an analysis the server made.
  nonisolated static let providerName = "DoDo Server"

  enum State: Equatable {
    case unknown
    case connected(Status)
    case unreachable
    /// The server was replaced or told to forget this phone.
    case rejected
  }

  private(set) var state = State.unknown
  private(set) var isSyncing = false
  /// Nil when no server is paired.
  private(set) var address: String? {
    didSet { defaults.set(address, forKey: Keys.address) }
  }
  /// Most analyses the server may buy in a day.
  var dailyAnalysisLimit: Int {
    didSet { defaults.set(dailyAnalysisLimit, forKey: Keys.dailyLimit) }
  }
  /// Feed URLs. Analysis is on for a show unless it is turned off, since the
  /// daily limit already caps what it costs.
  private var notAnalyzed: Set<String> {
    didSet { defaults.set(notAnalyzed.sorted(), forKey: Keys.notAnalyzed) }
  }
  private var lastContact: Date? {
    didSet { defaults.set(lastContact, forKey: Keys.lastContact) }
  }

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let token: any TokenStoring
  @ObservationIgnored private var modelContainer: ModelContainer?
  @ObservationIgnored private let session: URLSession
  @ObservationIgnored private let refresh: (PodcastInfoModel) async -> Void

  private enum Keys {
    static let address = "dodo_server_address"
    static let serverID = "dodo_server_id"
    static let dailyLimit = "dodo_server_daily_limit"
    static let notAnalyzed = "dodo_server_not_analyzed"
    static let lastContact = "dodo_server_last_contact"
    static let cursor = "dodo_server_cursor"
    static let sentProfile = "dodo_server_sent_profile"
  }

  init(
    defaults: UserDefaults, token: any TokenStoring, session: URLSession = AIProbe.session,
    refresh: @escaping (PodcastInfoModel) async -> Void = { _ = try? await BackgroundSyncManager.shared.refresh($0) }
  ) {
    self.defaults = defaults
    self.token = token
    self.session = session
    self.refresh = refresh
    address = defaults.string(forKey: Keys.address)
    dailyAnalysisLimit = defaults.object(forKey: Keys.dailyLimit) as? Int ?? 5
    notAnalyzed = Set(defaults.stringArray(forKey: Keys.notAnalyzed) ?? [])
    lastContact = defaults.object(forKey: Keys.lastContact) as? Date
  }

  func setModelContainer(_ container: ModelContainer) { modelContainer = container }

  var isPaired: Bool { address != nil }

  /// While true the phone leaves the followed shows to the server. A day
  /// without contact and it does them itself again.
  var isWorking: Bool {
    guard isPaired, state != .rejected, let lastContact else { return false }
    return Date().timeIntervalSince(lastContact) < 86_400
  }

  func analyzes(feedURL: String) -> Bool { !notAnalyzed.contains(feedURL) }

  func setAnalyzes(_ analyzes: Bool, feedURL: String) {
    if analyzes { notAnalyzed.remove(feedURL) } else { notAnalyzed.insert(feedURL) }
  }

  // MARK: - Pairing

  /// What the QR code on the server's page says.
  struct Offer: Identifiable, Equatable {
    var address: String
    var code: String
    var id: String { address + code }

    init?(_ url: URL) {
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      guard let address = items.first(where: { $0.name == "url" })?.value,
            let code = items.first(where: { $0.name == "code" })?.value
      else { return nil }
      self.address = address
      self.code = code
    }
  }

  func pair(address typed: String, code: String) async throws {
    guard let address = Self.normalized(typed) else { throw ServerError.badAddress }
    let body = try JSONEncoder().encode(["code": code.trimmingCharacters(in: .whitespaces)])
    let reply: PairReply
    do {
      reply = try await Self.decode(send("POST", "v1/pair", to: address, token: nil, body: body))
    } catch ServerError.http(403) {
      throw ServerError.wrongCode
    } catch ServerError.http(409) {
      throw ServerError.alreadyPaired
    }
    guard token.save(reply.token) else { throw ServerError.keychain }
    if defaults.string(forKey: Keys.serverID) != reply.serverID { defaults.removeObject(forKey: Keys.cursor) }
    defaults.set(reply.serverID, forKey: Keys.serverID)
    defaults.removeObject(forKey: Keys.sentProfile)
    self.address = address
    state = .unknown
    lastContact = Date()
    await sync()
  }

  /// Forgets the server here even when it can't be told.
  func remove() async {
    if let address { _ = try? await send("DELETE", "v1/pairing", to: address, token: token.load()) }
    token.save(nil)
    address = nil
    lastContact = nil
    state = .unknown
    for key in [Keys.sentProfile, Keys.cursor, Keys.serverID] { defaults.removeObject(forKey: key) }
  }

  /// "192.168.1.20:8787" is what people type.
  nonisolated static func normalized(_ typed: String) -> String? {
    var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.contains("://") { text = "http://" + text }
    while text.hasSuffix("/") { text.removeLast() }
    guard let parts = URLComponents(string: text), let host = parts.host, !host.isEmpty,
          ["http", "https"].contains(parts.scheme?.lowercased())
    else { return nil }
    return text
  }

  // MARK: - Sync

  /// Sends the profile if it changed, then collects what is new.
  func sync() async {
    guard let address, !isSyncing else { return }
    isSyncing = true
    defer { isSyncing = false }
    do {
      let health: Health = try await Self.decode(send("GET", "health", to: address, token: nil))
      // Another server at this address must not get the token or the shows.
      guard health.serverID == defaults.string(forKey: Keys.serverID), let secret = token.load() else {
        state = .rejected
        return
      }
      try await sendProfile(to: address, token: secret)
      lastContact = Date()
      try await collect(from: address, token: secret)
      state = .connected(try await Self.decode(send("GET", "v1/status", to: address, token: secret)))
    } catch ServerError.http(401) {
      state = .rejected
    } catch {
      if !Task.isCancelled { state = .unreachable }
      logger.info("Sync didn't finish: \(error.localizedDescription, privacy: .public)")
    }
  }

  func retryFailed() async {
    guard let address else { return }
    _ = try? await send("POST", "v1/retry", to: address, token: token.load())
    await sync()
  }

  #if os(iOS)
  /// Gets this session's changes to the server before iOS suspends the app.
  func syncBeforeSuspension() {
    guard isPaired else { return }
    var id = UIBackgroundTaskIdentifier.invalid
    let task = Task {
      await sync()
      UIApplication.shared.endBackgroundTask(id)
    }
    id = UIApplication.shared.beginBackgroundTask(withName: "DodoServer") { task.cancel() }
  }
  #endif

  // MARK: - Profile

  private func sendProfile(to address: String, token: String) async throws {
    guard let profile = try profile() else { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let body = try encoder.encode(profile)
    let digest = Data(SHA256.hash(data: body))
    guard digest != defaults.data(forKey: Keys.sentProfile) else { return }
    _ = try await send("PUT", "v1/profile", to: address, token: token, body: body)
    defaults.set(digest, forKey: Keys.sentProfile)
  }

  func profile(queue: [PlaybackEpisode] = AudioManager.shared.queue) throws -> Profile? {
    guard let context = modelContainer?.mainContext else { return nil }
    let shows = try context.fetch(FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.isSubscribed && $0.autoTranscribeNewEpisodes },
      sortBy: [SortDescriptor(\.rssUrl)]))
    let titles = Set(shows.map(\.title))

    // The phone leaves these downloads to the server, which would otherwise
    // only know a show's newest episodes.
    let weekAgo = Date().addingTimeInterval(-7 * 86_400)
    let transcribed = TranscriptStore.shared.existingEpisodeIds()
    let downloads = try context.fetch(FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.localAudioPath != nil })).filter {
        titles.contains($0.podcastTitle) && ($0.downloadedDate ?? .distantPast) > weekAgo
          && !transcribed.contains(EpisodeKeyUtils.makeKey(podcastTitle: $0.podcastTitle, episodeTitle: $0.episodeTitle))
      }
    let first = queue.filter { titles.contains($0.podcastTitle) }.map { $0.guid ?? $0.audioURL }
      + downloads.map(\.audioURL).sorted()

    return Profile(
      timeZone: TimeZone.current.identifier,
      dailyAnalysisLimit: dailyAnalysisLimit,
      shows: shows.map(show),
      upNext: first.filter { !$0.isEmpty })
  }

  private func show(_ podcast: PodcastInfoModel) -> Profile.Show {
    let language = podcast.feedLanguage
    var show = Profile.Show(
      feedURL: podcast.rssUrl, title: podcast.title,
      locale: language.isEmpty ? nil : YapTranscriptService.normalizeLocale(language),
      analyze: analyzes(feedURL: podcast.rssUrl))
    if show.analyze {
      let speakers = SpeakerContext.build(
        roster: podcast.hostNames,
        feedPeople: podcast.feedHostNames.map { PodcastPerson(name: $0, role: "host", group: nil) },
        author: podcast.feedAuthor, transcriptNames: [], transcriptIsLabelled: false)
      // The server fills in the two placeholders.
      let prompt = CloudAIService.shared.buildPrompt(
        type: .analysis, transcript: "{{transcript}}", episodeTitle: "{{episodeTitle}}",
        podcastTitle: podcast.title, podcastLanguage: language.isEmpty ? nil : language,
        formatHint: AISettingsManager.shared.formatHint(for: podcast.title), speakerBlock: speakers.promptBlock)
      show.systemPrompt = prompt.system
      show.userPrompt = prompt.user
    }
    return show
  }

  // MARK: - Results

  private func collect(from address: String, token: String) async throws {
    var cursor = defaults.integer(forKey: Keys.cursor)
    var refreshed: Set<String> = []
    // A result for an episode the phone hasn't seen yet is asked for again.
    // The ones after it are still saved now; saving them twice does nothing.
    var isWaiting = false
    var hasMore = true
    while hasMore {
      let page: ResultPage = try await Self.decode(send("GET", "v1/results?after=\(cursor)", to: address, token: token))
      for result in page.results {
        try Task.checkCancellation()
        if try await !save(result, refreshed: &refreshed), Date().timeIntervalSince(result.createdAt) < 86_400 {
          isWaiting = true
        }
        if !isWaiting { defaults.set(result.seq, forKey: Keys.cursor) }
      }
      cursor = page.cursor
      hasMore = page.hasMore
    }
  }

  /// False when the episode isn't in the library (yet).
  private func save(_ result: Result, refreshed: inout Set<String>) async throws -> Bool {
    guard let context = modelContainer?.mainContext else { return false }
    let feedURL = result.feedURL
    guard let podcast = try context.fetch(FetchDescriptor<PodcastInfoModel>(
      predicate: #Predicate { $0.rssUrl == feedURL })).first
    else { return true }  // Unfollowed since: nothing to wait for.

    var found = Self.episode(for: result, in: podcast)
    if found == nil, refreshed.insert(feedURL).inserted {
      await refresh(podcast)
      found = Self.episode(for: result, in: podcast)
    }
    guard let episode = found else { return false }

    // What the phone already has wins.
    switch result.kind {
    case .transcript:
      guard !TranscriptStore.shared.exists(episodeTitle: episode.title, podcastTitle: podcast.title) else { break }
      // Unreadable subtitles would be unreadable next time, too.
      _ = try? TranscriptStore.shared.saveTranscript(
        srtContent: result.text, episodeTitle: episode.title, podcastTitle: podcast.title,
        source: result.source == "rss" ? "rss" : "yapServer")
    case .analysis:
      saveAnalysis(result, of: episode, in: podcast, context: context)
    }
    return true
  }

  private func saveAnalysis(
    _ result: Result, of episode: PodcastEpisodeInfo, in podcast: PodcastInfoModel, context: ModelContext
  ) {
    guard let audioURL = episode.audioURL else { return }
    let (title, show) = (episode.title, podcast.title)
    let existing = (try? context.fetch(FetchDescriptor<EpisodeAIAnalysis>(predicate: #Predicate {
      $0.episodeAudioURL == audioURL || ($0.episodeTitle == title && $0.podcastTitle == show)
    }))) ?? []
    guard !existing.contains(where: \.hasAnalysis) else { return }

    var parsed = CloudAIService.decodeJSON(result.text, as: ParsedEpisodeAnalysisResponse.self)
    if parsed?.isEmpty == true { parsed = nil }
    let segments = TranscriptStore.shared.loadSegments(episodeTitle: title, podcastTitle: show) ?? []
    let analysis = CloudAIService.enrichQuotes(
      in: CloudAnalysisResult(
        type: .analysis, content: result.text, parsedAnalysis: parsed, provider: .openai,
        model: result.source, timestamp: result.createdAt, viaServer: true),
      segments: segments.map { QuotesFinder.Segment(startTime: $0.startTime, text: $0.text) })
    CloudAnalysisJobCoordinator.shared.saveToSwiftData(
      result: analysis, audioURL: existing.first?.episodeAudioURL ?? audioURL, episodeTitle: title,
      podcastTitle: show, type: .analysis, context: context)
    // An open analysis page reloads on this.
    NotificationCenter.default.post(
      name: .cloudAnalysisJobFinished, object: nil, userInfo: ["audioURL": audioURL])
  }

  /// By guid, then audio URL, then title: hosts rewrite the later ones.
  private static func episode(for result: Result, in podcast: PodcastInfoModel) -> PodcastEpisodeInfo? {
    if let guid = result.guid, let episode = podcast.episode(guid: guid) { return episode }
    if let audioURL = result.audioURL,
       let episode = podcast.latestEpisodes(50).first(where: {
         $0.audioURL.map(YapTranscriptService.strippingTimestamp) == audioURL
       }) { return episode }
    return podcast.episode(titled: result.episodeTitle)
  }

  // MARK: - HTTP

  private func send(
    _ method: String, _ path: String, to address: String, token: String?, body: Data? = nil
  ) async throws -> Data {
    guard let url = URL(string: "\(address)/\(path)") else { throw ServerError.badAddress }
    var request = URLRequest(url: url)
    request.httpMethod = method
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await session.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw ServerError.http(status) }
    return data
  }

  private static func decode<T: Decodable>(_ data: Data) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    do { return try decoder.decode(T.self, from: data) } catch { throw ServerError.notAServer }
  }
}

// MARK: - Wire format (dodo-server's openapi.yaml)

extension DodoServer {
  nonisolated struct Status: Decodable, Equatable, Sendable {
    struct Problem: Decodable, Equatable, Sendable {
      var title: String
      var message: String
    }
    var waiting: Int
    var running: Int
    var analysesToday: Int
    var aiConfigured: Bool
    var problems: [Problem]
  }

  nonisolated struct Profile: Encodable, Equatable, Sendable {
    struct Show: Encodable, Equatable, Sendable {
      var feedURL: String
      var title: String
      var locale: String?
      var analyze: Bool
      var systemPrompt: String?
      var userPrompt: String?
    }
    var timeZone: String
    var dailyAnalysisLimit: Int
    var shows: [Show]
    var upNext: [String]
  }

  private nonisolated struct Health: Decodable { var serverID: String }
  private nonisolated struct PairReply: Decodable { var token: String; var serverID: String }
  private nonisolated struct ResultPage: Decodable { var results: [Result]; var cursor: Int; var hasMore: Bool }

  private nonisolated struct Result: Decodable {
    enum Kind: String, Decodable { case transcript, analysis }
    var seq: Int
    var kind: Kind
    var feedURL: String
    var episodeTitle: String
    var guid: String?
    var audioURL: String?
    var text: String
    var source: String
    var createdAt: Date
  }

  enum ServerError: LocalizedError {
    case badAddress, wrongCode, alreadyPaired, keychain, notAServer
    case http(Int)

    var errorDescription: String? {
      switch self {
      case .badAddress: .appLocalizedNonisolated("That address isn't valid.")
      case .wrongCode: .appLocalizedNonisolated("The code is wrong. Check it on the server's page.")
      case .alreadyPaired: .appLocalizedNonisolated("The server is paired with another phone. Remove it there first.")
      case .keychain: .appLocalizedNonisolated("The Keychain couldn't save the server's token.")
      case .notAServer: .appLocalizedNonisolated("There is no DoDo Server at that address.")
      case .http(let status): String(format: .appLocalizedNonisolated("The server answered HTTP %lld."), status)
      }
    }
  }
}

// MARK: - Token

@MainActor
protocol TokenStoring {
  func load() -> String?
  /// Nil deletes it.
  @discardableResult func save(_ token: String?) -> Bool
}

/// This device only: each phone pairs for itself.
struct KeychainToken: TokenStoring {
  private var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.jn.PodcastAnalyzer.dodoServer",
      kSecAttrAccount as String: "token",
    ]
  }

  func load() -> String? {
    var item: AnyObject?
    let search = query.merging([kSecReturnData as String: true]) { _, new in new }
    guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }

  func save(_ token: String?) -> Bool {
    SecItemDelete(query as CFDictionary)
    guard let token else { return true }
    // Background refresh runs while the phone is locked.
    let item = query.merging([
      kSecValueData as String: Data(token.utf8),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]) { _, new in new }
    return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
  }
}
