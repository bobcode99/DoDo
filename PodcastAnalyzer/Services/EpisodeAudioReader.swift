//
//  EpisodeAudioReader.swift
//  PodcastAnalyzer
//
//  Reads an episode's audio from any point. An episode that isn't downloaded
//  is fetched from its start, only as far as the caller has read.
//

import AVFoundation
import Foundation

actor EpisodeAudioReader {
  private let file: URL
  /// Nil for an episode on the device. Later requests go to the address the
  /// first one was sent on to: a host that inserts adverts can answer the
  /// original link with a different file each time.
  private var remote: URL?
  private let duration: TimeInterval?
  private let allowsCellular: Bool
  private var loadedBytes = 0
  private var totalBytes: Int?
  private var audio: AVAudioFile?

  /// About twenty minutes at 128 kbps.
  private static let cellularBytes = 20_000_000

  init(localFile: URL) {
    file = localFile
    remote = nil
    duration = nil
    allowsCellular = true
  }

  /// `duration` is the feed's, to judge how many bytes a second of audio takes.
  init(remote: URL, duration: TimeInterval?, allowsCellular: Bool) {
    // Always .mp3: a link ending in .php or nothing would make the reader refuse the file.
    file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp3")
    self.remote = remote
    self.duration = duration
    self.allowsCellular = allowsCellular
  }

  deinit {
    if remote != nil { try? FileManager.default.removeItem(at: file) }
  }

  private var isWhole: Bool { remote == nil || totalBytes.map { loadedBytes >= $0 } ?? false }

  /// Nil past the end of the episode. Can hold less than `seconds`.
  func buffer(at time: TimeInterval, seconds: TimeInterval) async throws -> sending AVAudioPCMBuffer? {
    while true {
      try Task.checkCancellation()
      if let buffer = read(at: time, seconds: seconds) { return buffer }
      if isWhole {
        // Nothing opened at all: not the end, but a file this can't read.
        guard audio != nil else { throw CocoaError(.fileReadCorruptFile) }
        return nil
      }
      try await loadMore(for: time + seconds)
    }
  }

  private func read(at time: TimeInterval, seconds: TimeInterval) -> sending AVAudioPCMBuffer? {
    if audio == nil { audio = try? AVAudioFile(forReading: file) }
    guard let audio else { return nil }
    let format = audio.processingFormat
    let position = AVAudioFramePosition(time * format.sampleRate)
    guard position < audio.length,
      let buffer = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * format.sampleRate))
    else { return nil }
    audio.framePosition = position
    // The header can promise more than is loaded so far; reading there fails.
    guard (try? audio.read(into: buffer)) != nil, buffer.frameLength > 0 else { return nil }
    return buffer
  }

  // ponytail: works for MP3, which can be read without its end. An M4A that
  // isn't downloaded may load whole before it opens.
  private func loadMore(for time: TimeInterval) async throws {
    guard let remote else { return }
    let bytesPerSecond = if let totalBytes, let duration, duration > 0 {
      Double(totalBytes) / duration
    } else {
      16_000.0
    }
    // Room for the cover in the header and a rate that varies.
    let wanted = Int((time + 60) * bytesPerSecond * 1.05) + 500_000
    let step = min(max(wanted - loadedBytes, 1_000_000), 20_000_000)

    var request = URLRequest(url: remote)
    request.setValue("bytes=\(loadedBytes)-\(loadedBytes + step - 1)", forHTTPHeaderField: "Range")
    // It all comes on top of what the player streams, so catching up on a long
    // stretch waits for Wi-Fi.
    let isAllowed = allowsCellular || wanted - loadedBytes < Self.cellularBytes
    request.allowsExpensiveNetworkAccess = isAllowed
    request.allowsConstrainedNetworkAccess = isAllowed
    // To disk: a host without ranges sends the whole episode.
    let (part, response) = try await URLSession.shared.download(for: request)
    defer { try? FileManager.default.removeItem(at: part) }
    let size = try part.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard let http = response as? HTTPURLResponse, size > 0 else { throw URLError(.badServerResponse) }
    switch http.statusCode {
    case 206:
      totalBytes = http.value(forHTTPHeaderField: "Content-Range")?
        .split(separator: "/").last.flatMap { Int($0) }
    case 200:
      // No ranges here, so this is the whole file.
      loadedBytes = 0
      totalBytes = size
    default:
      throw URLError(.badServerResponse)
    }
    if loadedBytes == 0 {
      try? FileManager.default.removeItem(at: file)
      try FileManager.default.moveItem(at: part, to: file)
      self.remote = http.url ?? remote
    } else {
      let handle = try FileHandle(forWritingTo: file)
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: Data(contentsOf: part, options: .mappedIfSafe))
    }
    loadedBytes += size
    // Opened again: an open file keeps the length it was opened with.
    audio = nil
  }
}
