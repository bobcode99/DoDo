//
//  DodoServerTests.swift
//  PodcastAnalyzerTests
//

import Foundation
import SwiftData
import Synchronization
import Testing
@testable import PodcastAnalyzer

/// A dodo-server that answers from `replies` and remembers what it was sent.
private nonisolated final class StubServer: URLProtocol {
  struct State {
    var isOff = false
    var serverID = "server-1"
    var results = "[]"
    var cursor = 0
    var seen: [String] = []
    var profiles: [Data] = []
  }
  static let state = Mutex(State())

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    guard let url = request.url, let method = request.httpMethod else { return }
    let body = request.httpBodyStream.map(Self.read)
    let hasToken = request.value(forHTTPHeaderField: "Authorization") == "Bearer secret"
    let reply: (Int, String)? = Self.state.withLock { state in
      guard !state.isOff else { return nil }
      state.seen.append("\(method) \(url.path())\(url.query().map { "?\($0)" } ?? "")")
      switch (method, url.path()) {
      case ("GET", "/health"):
        return (200, #"{"status":"ok","apiVersion":1,"serverID":"\#(state.serverID)"}"#)
      case ("POST", "/v1/pair"):
        let right = body == Data(#"{"code":"GOOD"}"#.utf8)
        return right ? (200, #"{"token":"secret","serverID":"\#(state.serverID)"}"#) : (403, "{}")
      case _ where !hasToken:
        return (401, "{}")
      case ("PUT", "/v1/profile"):
        state.profiles.append(body ?? Data())
        return (204, "")
      case ("GET", "/v1/results"):
        return (200, #"{"results":\#(state.results),"cursor":\#(state.cursor),"hasMore":false}"#)
      case ("GET", "/v1/status"):
        return (200, #"{"waiting":0,"running":1,"failed":0,"analysesToday":2,"dailyAnalysisLimit":5,"aiConfigured":true,"problems":[]}"#)
      default:
        return (204, "")
      }
    }
    guard let reply, let response = HTTPURLResponse(url: url, statusCode: reply.0, httpVersion: nil, headerFields: nil) else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(reply.1.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  private static func read(_ stream: InputStream) -> Data {
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer[..<count]) }
    return data
  }
}

@MainActor
private final class MemoryToken: TokenStoring {
  private var token: String?
  func load() -> String? { token }
  func save(_ token: String?) -> Bool { self.token = token; return true }
}

@MainActor
@Suite("DoDo Server", .serialized)
struct DodoServerTests {
  private let container: ModelContainer
  private let defaults: UserDefaults
  private let show: PodcastInfoModel
  private static let feed = "https://f.example/feed"

  init() throws {
    let schema = Schema([
      EpisodeTranscriptModel.self, PodcastInfoModel.self, PodcastEpisodeModel.self,
      EpisodeAIAnalysis.self, EpisodeDownloadModel.self,
    ])
    container = try ModelContainer(for: schema, configurations: [
      ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none),
    ])
    defaults = try #require(UserDefaults(suiteName: "DodoServerTests"))
    defaults.removePersistentDomain(forName: "DodoServerTests")
    StubServer.state.withLock { $0 = .init() }
    TranscriptStore.shared.setModelContainer(container)
    show = PodcastInfoModel(podcastInfo: Self.info(["Old"]), lastUpdated: Date())
    show.isSubscribed = true
    show.autoTranscribeNewEpisodes = true
    container.mainContext.insert(show)
    try show.mergeFeed(Self.info(["Old"]), preservedKeys: [])
    try container.mainContext.save()
  }

  private static func info(_ titles: [String]) -> PodcastInfo {
    PodcastInfo(
      title: "Show", description: nil,
      episodes: titles.map { PodcastEpisodeInfo(title: $0, audioURL: "https://a.example/\($0).mp3?timestamp=1", guid: "guid-\($0)") },
      rssUrl: feed, imageURL: "", language: "zh-tw")
  }

  private func makeServer(refresh: @escaping (PodcastInfoModel) async -> Void = { _ in }) -> DodoServer {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubServer.self]
    let server = DodoServer(
      defaults: defaults, token: MemoryToken(), session: URLSession(configuration: configuration), refresh: refresh)
    server.setModelContainer(container)
    return server
  }

  private func result(_ seq: Int, _ kind: String, _ title: String, text: String, at date: Date = Date()) -> String {
    let encoded = (try? JSONEncoder().encode(text)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
    return """
      {"seq":\(seq),"kind":"\(kind)","feedURL":"\(Self.feed)","showTitle":"Show","episodeTitle":"Renamed",\
      "guid":"guid-\(title)","text":\(encoded),"source":"gemma","createdAt":"\(date.ISO8601Format())"}
      """
  }

  private static let srt = "1\n00:00:01,000 --> 00:00:02,000\nTo be or not to be.\n"
  private static let analysis = #"```json{"overview":"o","notableQuotes":["To be or not to be."]}```"#

  private func serve(_ results: [String]) {
    StubServer.state.withLock { $0.results = "[\(results.joined(separator: ","))]"; $0.cursor = results.count }
  }

  private var analyses: [EpisodeAIAnalysis] {
    get throws { try container.mainContext.fetch(FetchDescriptor<EpisodeAIAnalysis>()) }
  }

  @Test("Pairing sends the shows and saves what is ready")
  func pairs() async throws {
    serve([result(1, "transcript", "Old", text: Self.srt), result(2, "analysis", "Old", text: Self.analysis)])
    let server = makeServer()
    try await server.pair(address: "nas.local:8787/", code: "GOOD")

    #expect(server.address == "http://nas.local:8787")
    #expect(server.isWorking)
    guard case .connected(let status) = server.state else { Issue.record("\(server.state)"); return }
    #expect(status.analysesToday == 2)

    let sent = try #require(StubServer.state.withLock { $0.profiles.first })
    let profile = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
    let shows = try #require(profile["shows"] as? [[String: Any]])
    #expect(shows.count == 1)
    #expect(shows[0]["feedURL"] as? String == Self.feed)
    #expect(shows[0]["locale"] as? String == "zh-TW")
    let prompt = try #require(shows[0]["userPrompt"] as? String)
    #expect(prompt.contains("Episode: {{episodeTitle}}") && prompt.hasSuffix("{{transcript}}"))

    #expect(TranscriptStore.shared.exists(episodeTitle: "Old", podcastTitle: "Show"))
    let row = try #require(try analyses.first)
    #expect(row.episodeAudioURL == "https://a.example/Old.mp3?timestamp=1")
    #expect(row.provider == DodoServer.providerName && row.model == "gemma")
    #expect(row.parsedAnalysis?.notableQuotes.first?.timeInSeconds == 1)
  }

  @Test("A wrong code connects nothing")
  func wrongCode() async {
    let server = makeServer()
    await #expect(throws: DodoServer.ServerError.self) { try await server.pair(address: "nas.local", code: "BAD") }
    #expect(!server.isPaired)
  }

  @Test("What the phone already has wins")
  func existingWins() async throws {
    try TranscriptStore.shared.saveTranscript(
      srtContent: "1\n00:00:00,000 --> 00:00:01,000\nMine.\n", episodeTitle: "Old", podcastTitle: "Show", source: "local")
    let mine = EpisodeAIAnalysis(episodeAudioURL: "https://moved.example/x.mp3", episodeTitle: "Old", podcastTitle: "Show")
    mine.rawResponse = "mine"
    container.mainContext.insert(mine)
    serve([result(1, "transcript", "Old", text: Self.srt), result(2, "analysis", "Old", text: Self.analysis)])
    try await makeServer().pair(address: "nas.local", code: "GOOD")

    #expect(TranscriptStore.shared.plainText(episodeTitle: "Old", podcastTitle: "Show") == "Mine.")
    #expect(try analyses.map(\.rawResponse) == ["mine"])
  }

  @Test("An episode the phone hasn't seen makes it refresh the show once")
  func refreshesForANewEpisode() async throws {
    serve([result(1, "transcript", "New", text: Self.srt), result(2, "analysis", "New", text: Self.analysis)])
    var refreshes = 0
    try await makeServer { show in
      refreshes += 1
      _ = try? show.mergeFeed(Self.info(["New", "Old"]), preservedKeys: [])
      try? show.modelContext?.save()
    }.pair(address: "nas.local", code: "GOOD")
    #expect(refreshes == 1)
    #expect(TranscriptStore.shared.exists(episodeTitle: "New", podcastTitle: "Show"))
    #expect(try analyses.count == 1)
  }

  @Test("A result without its episode is asked for again, for a day")
  func waitsForTheEpisode() async throws {
    let server = makeServer()
    serve([result(1, "transcript", "Unknown", text: Self.srt), result(2, "transcript", "Old", text: Self.srt)])
    try await server.pair(address: "nas.local", code: "GOOD")
    #expect(TranscriptStore.shared.exists(episodeTitle: "Old", podcastTitle: "Show"))
    await server.sync()
    #expect(StubServer.state.withLock { $0.seen.filter { $0.contains("results") } }
      == ["GET /v1/results?after=0", "GET /v1/results?after=0"])

    serve([result(1, "transcript", "Unknown", text: Self.srt, at: .now.addingTimeInterval(-90_000)),
           result(2, "transcript", "Old", text: Self.srt)])
    await server.sync()
    await server.sync()
    #expect(StubServer.state.withLock { $0.seen.last { $0.contains("results") } } == "GET /v1/results?after=2")
  }

  @Test("The profile goes out only when it changed")
  func sendsChangesOnly() async throws {
    let server = makeServer()
    try await server.pair(address: "nas.local", code: "GOOD")
    await server.sync()
    #expect(StubServer.state.withLock { $0.profiles.count } == 1)
    server.setAnalyzes(false, feedURL: Self.feed)
    await server.sync()
    #expect(StubServer.state.withLock { $0.profiles.count } == 2)
    #expect(try server.profile(queue: [])?.shows.first?.userPrompt == nil)
  }

  @Test("Another server at the address gets neither the token nor the shows")
  func replacedServer() async throws {
    let server = makeServer()
    try await server.pair(address: "nas.local", code: "GOOD")
    StubServer.state.withLock { $0.serverID = "other"; $0.seen = [] }
    await server.sync()
    #expect(server.state == .rejected)
    #expect(!server.isWorking)
    #expect(StubServer.state.withLock { $0.seen } == ["GET /health"])
  }

  @Test("After a day without the server the phone takes over again")
  func takesOver() async throws {
    let server = makeServer()
    try await server.pair(address: "nas.local", code: "GOOD")
    StubServer.state.withLock { $0.isOff = true }
    await server.sync()
    #expect(server.state == .unreachable && server.isWorking)
    defaults.set(Date().addingTimeInterval(-90_000), forKey: "dodo_server_last_contact")
    #expect(!makeServer().isWorking)
  }

  @Test("Removing works with the server off")
  func removes() async throws {
    let server = makeServer()
    try await server.pair(address: "nas.local", code: "GOOD")
    StubServer.state.withLock { $0.isOff = true }
    await server.remove()
    #expect(!server.isPaired && !makeServer().isPaired)
  }

  @Test("Addresses people type", arguments: [
    ("192.168.1.20:8787", "http://192.168.1.20:8787"), (" https://nas.example/ ", "https://nas.example"),
    ("ftp://nas", nil), ("", nil),
  ])
  func addresses(typed: String, expected: String?) {
    #expect(DodoServer.normalized(typed) == expected)
  }

  @Test("The QR code's link")
  func offer() throws {
    let link = "podcastanalyzer://pair-server?url=http%3A%2F%2F192.168.1.20%3A8787&code=ABCD2345"
    let url = try #require(URL(string: link))
    let offer = try #require(DodoServer.Offer(url))
    #expect(offer.address == "http://192.168.1.20:8787" && offer.code == "ABCD2345")
    let bare = try #require(URL(string: "podcastanalyzer://pair-server"))
    #expect(DodoServer.Offer(bare) == nil)
  }
}
