import AVFoundation
import Foundation
import ShazamKit

nonisolated struct EndingSong: Codable, Hashable, Identifiable {
  let title: String
  let artist: String
  let url: URL
  var artworkURL: URL?

  var id: URL { url }
}

/// Finds the song some shows play at the end of an episode, by asking Shazam
/// about three short samples. Nothing is played, and an episode that isn't
/// downloaded only costs the end of its file.
nonisolated enum EndingSongFinder {
  private static let defaultsKey = "endingSongs"
  private static let sampleSeconds = 12.0
  /// Seconds before the end. A song runs three to four minutes, so at least one
  /// lands inside it even with a talk or an ad after it.
  private static let sampleStarts = [210.0, 135, 60]
  /// Over three minutes at 320 kbps, eight at 128.
  private static let tailBytes = 8_000_000

  /// Nil when the episode was never checked, empty when it has no song.
  static func saved(for episodeID: String) -> [EndingSong]? {
    all()[episodeID]
  }

  @concurrent
  static func find(episodeID: String, audioURL: URL, localFile: URL?) async throws -> [EndingSong] {
    let songs: [EndingSong]
    if let localFile {
      songs = try await recognize(endOf: localFile)
    } else {
      let tail = try await downloadTail(of: audioURL)
      defer { try? FileManager.default.removeItem(at: tail) }
      songs = try await recognize(endOf: tail)
    }
    await save(songs, for: episodeID)
    return songs
  }

  /// Where to read, as frame positions; none before the start of the audio.
  static func samplePositions(length: Int64, sampleRate: Double) -> [Int64] {
    sampleStarts.map { length - Int64($0 * sampleRate) }.filter { $0 >= 0 }
  }

  // ponytail: works for MP3, which can be read from any point. An M4A that
  // isn't downloaded fails to open, and the row says to download it.
  private static func downloadTail(of url: URL) async throws -> URL {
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

  private static func recognize(endOf url: URL) async throws -> [EndingSong] {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    var songs: [EndingSong] = []
    for position in samplePositions(length: file.length, sampleRate: format.sampleRate) {
      file.framePosition = position
      guard let buffer = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleSeconds * format.sampleRate))
      else { continue }
      try file.read(into: buffer)
      let generator = SHSignatureGenerator()
      try generator.append(buffer, at: nil)
      switch await SHSession().result(from: generator.signature()) {
      case .match(let match):
        guard let item = match.mediaItems.first, let title = item.title,
          let link = item.appleMusicURL ?? item.webURL
        else { continue }
        let song = EndingSong(title: title, artist: item.artist ?? "", url: link, artworkURL: item.artworkURL)
        if !songs.contains(where: { $0.title == title && $0.artist == song.artist }) { songs.append(song) }
      case .noMatch: continue
      case .error(let error, _):
        // One song is an answer, even if a later sample couldn't be checked.
        if songs.isEmpty { throw error }
      }
    }
    return songs
  }

  // MARK: - Storage

  private static func all() -> [String: [EndingSong]] {
    guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return [:] }
    return (try? JSONDecoder().decode([String: [EndingSong]].self, from: data)) ?? [:]
  }

  @MainActor
  static func save(_ songs: [EndingSong], for episodeID: String) {
    var all = all()
    all[episodeID] = songs
    UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: defaultsKey)
  }
}
