import AVFoundation
import Foundation
import ShazamKit

nonisolated struct EpisodeSong: Codable, Hashable, Identifiable {
  let title: String
  let artist: String
  let url: URL
  var artworkURL: URL?
  /// About where it starts in the episode. Nil when the episode's length isn't known.
  var time: TimeInterval?

  var id: URL { url }
}

/// Finds the songs in an episode by asking Shazam about a short sample every
/// half minute. Nothing is played. A search goes on after its page closes.
@Observable
final class SongFinder {
  static let shared = SongFinder()

  struct Findings: Codable, Equatable {
    var songs: [EpisodeSong]
    /// False when only the end was checked, because the episode isn't downloaded.
    var coversWholeEpisode: Bool
    /// Stopped, or cut off by an error, with songs found by then.
    var isUnfinished: Bool?
  }

  enum Status: Equatable {
    /// How much is checked, 0 to 1, and what turned up so far.
    case searching(Double, [EpisodeSong])
    case failed
  }

  private static let defaultsKey = "episodeSongs"

  private var findings: [String: Findings]
  private var statuses: [String: Status] = [:]
  private var tasks: [String: Task<Void, Never>] = [:]

  private init() {
    let saved = UserDefaults.standard.data(forKey: Self.defaultsKey)
    findings = saved.flatMap { try? JSONDecoder().decode([String: Findings].self, from: $0) } ?? [:]
  }

  /// Nil when the episode was never checked.
  func findings(for episodeID: String) -> Findings? { findings[episodeID] }
  func status(for episodeID: String) -> Status? { statuses[episodeID] }

  struct EpisodeSongs: Equatable {
    let title: String
    let songs: [EpisodeSong]
  }

  /// The episodes of a show with songs in them, last title first: most shows
  /// number theirs.
  func songs(inShow podcastTitle: String) -> [EpisodeSongs] {
    let prefix = EpisodeKeyUtils.makeKey(podcastTitle: podcastTitle, episodeTitle: "")
    return findings
      .filter { $0.key.hasPrefix(prefix) && !$0.value.songs.isEmpty }
      .map { EpisodeSongs(title: String($0.key.dropFirst(prefix.count)), songs: $0.value.songs) }
      .sorted { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
  }

  func search(episodeID: String, audioURL: URL, localFile: URL?, duration: TimeInterval?) {
    guard tasks[episodeID] == nil else { return }
    statuses[episodeID] = .searching(0, [])
    tasks[episodeID] = Task {
      do {
        let songs = try await Self.songs(audioURL: audioURL, localFile: localFile, duration: duration) {
          guard !Task.isCancelled else { return }
          self.statuses[episodeID] = .searching($0, $1)
        }
        guard !Task.isCancelled else { return }
        save(Findings(songs: songs, coversWholeEpisode: localFile != nil), for: episodeID)
        statuses[episodeID] = nil
      } catch {
        // `stop` has cleaned up, and a new search can be on its way.
        guard !Task.isCancelled else { return }
        keepUnfinished(episodeID)
        statuses[episodeID] = .failed
      }
      tasks[episodeID] = nil
    }
  }

  func stop(episodeID: String) {
    tasks.removeValue(forKey: episodeID)?.cancel()
    keepUnfinished(episodeID)
    statuses[episodeID] = nil
  }

  private func keepUnfinished(_ episodeID: String) {
    guard case .searching(_, let songs) = statuses[episodeID], !songs.isEmpty else { return }
    let known = findings[episodeID]?.songs ?? []
    save(
      Findings(
        songs: songs.reduce(known) { Self.merge($1, into: $0) }, coversWholeEpisode: false, isUnfinished: true),
      for: episodeID)
  }

  func save(_ found: Findings?, for episodeID: String) {
    findings[episodeID] = found
    UserDefaults.standard.set(try? JSONEncoder().encode(findings), forKey: Self.defaultsKey)
  }
}

// MARK: - Searching

extension SongFinder {
  private nonisolated static let sampleSeconds = 12.0
  /// Finds any song heard for 42 seconds or more.
  private nonisolated static let sampleSpacing = 30.0
  /// Shazam turns requests away when they come much faster than this allows.
  private nonisolated static let requestsAtOnce = 2
  /// Over three minutes at 320 kbps, eight at 128.
  private nonisolated static let tailBytes = 8_000_000

  typealias Progress = @MainActor (Double, [EpisodeSong]) -> Void

  @concurrent
  nonisolated static func songs(
    audioURL: URL, localFile: URL?, duration: TimeInterval?, onProgress: Progress
  ) async throws -> [EpisodeSong] {
    if let localFile {
      return try await scan(localFile, startsAt: { _ in 0 }, onProgress: onProgress)
    }
    let tail = try await downloadTail(of: audioURL)
    defer { try? FileManager.default.removeItem(at: tail) }
    return try await scan(tail, startsAt: { length in duration.map { $0 - length } }, onProgress: onProgress)
  }

  /// Sample positions in seconds, last first: a show's song is most often at
  /// the end, so it turns up within seconds.
  nonisolated static func sampleTimes(length: TimeInterval) -> [TimeInterval] {
    stride(from: length - sampleSeconds, through: 0, by: -sampleSpacing).map(\.self)
  }

  /// Back from a sample to where its song began, given how far into the song
  /// the sample is. Not past the sample before, which wasn't this song or gives
  /// its own answer. The first sample has none, and can point before the file.
  nonisolated static func songStart(sampleAt time: TimeInterval, matchOffset: TimeInterval) -> TimeInterval {
    let start = time - max(matchOffset, 0)
    return time < sampleSpacing ? start : max(start, time - sampleSpacing)
  }

  /// One entry per song, at the earliest place it was heard, in episode order.
  nonisolated static func merge(_ song: EpisodeSong, into songs: [EpisodeSong]) -> [EpisodeSong] {
    var songs = songs
    if let index = songs.firstIndex(where: { $0.title == song.title && $0.artist == song.artist }) {
      if let time = song.time, let known = songs[index].time { songs[index].time = min(time, known) }
    } else {
      songs.append(song)
    }
    return songs.sorted { ($0.time ?? 0) < ($1.time ?? 0) }
  }

  /// `startsAt` says where the file begins in the episode, given its length.
  /// Its share of the bytes can't: music takes far more of them than talk.
  private nonisolated static func scan(
    _ url: URL, startsAt: (TimeInterval) -> TimeInterval?, onProgress: Progress
  ) async throws -> [EpisodeSong] {
    let file = try AVAudioFile(forReading: url)
    let length = Double(file.length) / file.processingFormat.sampleRate
    let fileStart = startsAt(length)
    let times = sampleTimes(length: length)
    var waiting = times[...]
    var songs: [EpisodeSong] = []

    try await withThrowingTaskGroup(of: EpisodeSong?.self) { group in
      func askAboutNext() throws {
        guard let time = waiting.popFirst() else { return }
        let signature = try signature(of: file, at: time)
        group.addTask { try await song(matching: signature, at: time, fileStart: fileStart) }
      }
      for _ in 0..<requestsAtOnce { try askAboutNext() }
      var checked = 0
      for try await song in group {
        // Shazam's answers come back all the same after a cancel.
        try Task.checkCancellation()
        checked += 1
        if let song { songs = merge(song, into: songs) }
        await onProgress(Double(checked) / Double(times.count), songs)
        try askAboutNext()
      }
    }
    return songs
  }

  private nonisolated static func signature(of file: AVAudioFile, at time: TimeInterval) throws -> SHSignature {
    let format = file.processingFormat
    guard let buffer = AVAudioPCMBuffer(
      pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleSeconds * format.sampleRate))
    else { throw CocoaError(.fileReadUnknown) }
    file.framePosition = AVAudioFramePosition(time * format.sampleRate)
    try file.read(into: buffer)
    let generator = SHSignatureGenerator()
    try generator.append(buffer, at: nil)
    return generator.signature()
  }

  private nonisolated static func song(
    matching signature: SHSignature, at time: TimeInterval, fileStart: TimeInterval?
  ) async throws -> EpisodeSong? {
    var attempt = 1
    while true {
      switch await SHSession().result(from: signature) {
      case .match(let match):
        guard let item = match.mediaItems.first, let title = item.title, let url = item.appleMusicURL ?? item.webURL
        else { return nil }
        let start = songStart(sampleAt: time, matchOffset: item.matchOffset)
        return EpisodeSong(
          title: title, artist: item.artist ?? "", url: url, artworkURL: item.artworkURL,
          time: fileStart.map { max($0 + start, 0) })
      case .noMatch:
        return nil
      case .error(let error, _):
        // Silence has no signature.
        if (error as? SHError)?.code == .signatureInvalid { return nil }
        guard attempt < 4 else { throw error }
        try await Task.sleep(for: .seconds(3 * attempt))
        attempt += 1
      }
    }
  }

  // ponytail: works for MP3, which can be read from any point. An M4A that
  // isn't downloaded fails to open, and the page says to download it.
  private nonisolated static func downloadTail(of url: URL) async throws -> URL {
    var request = URLRequest(url: url)
    request.setValue("bytes=-\(tailBytes)", forHTTPHeaderField: "Range")
    let (file, response) = try await URLSession.shared.download(for: request)
    // Always .mp3: a link ending in .php or nothing would make the reader refuse the file.
    let tail = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp3")
    try FileManager.default.moveItem(at: file, to: tail)
    guard let status = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status else {
      try? FileManager.default.removeItem(at: tail)
      throw URLError(.badServerResponse)
    }
    return tail
  }
}
