//
//  FileStorageError.swift
//  PodcastAnalyzer
//
//  Created by Bob on 2025/12/17.
//

//
//  FileStorageManager.swift
//  PodcastAnalyzer
//
//  Manages file storage for podcast audio, images, and captions
//

import CryptoKit
import Foundation
import OSLog

enum FileStorageError: LocalizedError {
  case invalidURL
  case fileNotFound
  case saveFailed(Error)
  case deleteFailed(Error)
  case directoryCreationFailed(Error)

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      return "Invalid file URL"
    case .fileNotFound:
      return "File not found"
    case .saveFailed(let error):
      return String(format: String.appLocalizedNonisolated("Failed to save file: %@"), error.localizedDescription)
    case .deleteFailed(let error):
      return String(format: String.appLocalizedNonisolated("Failed to delete file: %@"), error.localizedDescription)
    case .directoryCreationFailed(let error):
      return "Failed to create directory: \(error.localizedDescription)"
    }
  }
}

actor FileStorageManager {
  static let shared = FileStorageManager()

  private let fileManager = FileManager.default
  private let logger = Logger(subsystem: "com.podcast.analyzer", category: "FileStorage")

  // MARK: - Directory Structure

  private var documentsDirectory: URL {
    fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }

  private var libraryDirectory: URL {
    fileManager.urls(for: .libraryDirectory, in: .userDomainMask)[0]
  }

  // Audio files in Application Support (proper location for macOS app-managed files)
  private var audioDirectory: URL {
    Self.platformAudioDirectory(fileManager: fileManager)
  }

  /// Audio storage directory: Application Support on macOS (better permissions for app-managed
  /// files), Library on iOS. `nonisolated` so callers off the actor (background scans, other
  /// services) don't need to hop through `FileStorageManager.shared`.
  nonisolated static func platformAudioDirectory(fileManager: FileManager = .default) -> URL {
    #if os(macOS)
    let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return appSupport.appendingPathComponent("PodcastAnalyzer/Audio", isDirectory: true)
    #else
    let library = fileManager.urls(for: .libraryDirectory, in: .userDomainMask)[0]
    return library.appendingPathComponent("Audio", isDirectory: true)
    #endif
  }

  // Log files in Documents (user can access via Files app)
  var logsDirectory: URL {
    documentsDirectory.appendingPathComponent("Logs", isDirectory: true)
  }

  // Temporary downloads
  private var tempDirectory: URL {
    fileManager.temporaryDirectory.appendingPathComponent("Downloads", isDirectory: true)
  }

  private init() {
    // Compute directory URLs inline (actor computed properties aren't accessible from nonisolated init)
    let fm = FileManager.default
    let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let dirs = [
      docs.appendingPathComponent("Logs", isDirectory: true),
      fm.temporaryDirectory.appendingPathComponent("Downloads", isDirectory: true)
    ]
    for dir in dirs where !fm.fileExists(atPath: dir.path) {
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try? Self.prepareAudioDirectory()
  }

  // MARK: - Directory Management

  private func createDirectories() {
    let directories = [audioDirectory, logsDirectory, tempDirectory]

    // Only create if it doesn't exist
    for directory in directories where !fileManager.fileExists(atPath: directory.path) {
      do {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        logger.info("Created directory: \(directory.path)")
      } catch {
        logger.error(
          "Failed to create directory \(directory.path): \(error.localizedDescription)")
      }
    }
  }

  // MARK: - Audio File Management
  // `nonisolated`: the download delegate must file a download before it returns.

  nonisolated static let audioExtensions = ["mp3", "m4a", "aac", "wav", "flac", "ogg", "opus"]

  /// Creates the audio directory and keeps it out of device backups: every file
  /// in it can be downloaded again.
  nonisolated static func prepareAudioDirectory() throws {
    var directory = platformAudioDirectory()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
  }

  /// File name, without extension, of an episode's audio.
  nonisolated static func audioBaseName(podcast: String, episode: String) -> String {
    let name = sanitizeFileName("\(podcast)_\(episode)")
    // A file name holds 255 bytes, extension included. Names that already fit
    // stay as they are.
    guard name.utf8.count > 251 else { return name }
    let hash = SHA256.hash(data: Data(name.utf8)).prefix(8)
      .map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    var head = ""
    var bytes = 0
    for character in name {
      bytes += String(character).utf8.count
      if bytes > 250 - hash.utf8.count - 1 { break }
      head.append(character)
    }
    return "\(head)~\(hash)"
  }

  /// Whether the audio file named `baseName` (lowercased) can be one of this show's.
  nonisolated static func audioFile(_ baseName: String, mayBelongTo podcast: String) -> Bool {
    let prefix = sanitizeFileName("\(podcast)_").lowercased()
    if baseName.hasPrefix(prefix) { return true }
    // A shortened name may be cut inside the show title.
    guard let tilde = baseName.lastIndex(of: "~") else { return false }
    return prefix.hasPrefix(baseName[..<tilde])
  }

  /// The episode's audio file, if there is one.
  nonisolated static func existingAudioFile(episodeTitle: String, podcastTitle: String) -> URL? {
    let directory = platformAudioDirectory()
    let baseName = audioBaseName(podcast: podcastTitle, episode: episodeTitle)
    return audioExtensions.lazy
      .map { directory.appendingPathComponent("\(baseName).\($0)") }
      .first { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// Moves a downloaded file into place, replacing any earlier copy.
  nonisolated static func saveAudioFile(
    from sourceURL: URL, episodeTitle: String, podcastTitle: String, fileExtension: String
  ) throws -> URL {
    let ext = fileExtension.lowercased()
    do {
      try prepareAudioDirectory()
      try deleteAudioFile(episodeTitle: episodeTitle, podcastTitle: podcastTitle)
      let baseName = audioBaseName(podcast: podcastTitle, episode: episodeTitle)
      let destination = platformAudioDirectory()
        .appendingPathComponent("\(baseName).\(audioExtensions.contains(ext) ? ext : "mp3")")
      try FileManager.default.moveItem(at: sourceURL, to: destination)
      return destination
    } catch {
      throw FileStorageError.saveFailed(error)
    }
  }

  /// Deletes the episode's audio file. Nothing to delete is not an error.
  nonisolated static func deleteAudioFile(episodeTitle: String, podcastTitle: String) throws {
    while let url = existingAudioFile(episodeTitle: episodeTitle, podcastTitle: podcastTitle) {
      do {
        try FileManager.default.removeItem(at: url)
      } catch {
        throw FileStorageError.deleteFailed(error)
      }
    }
  }

  // MARK: - Storage Info

  /// Gets total size of stored audio files
  func getTotalAudioSize() -> Int64 {
    guard
      let enumerator = fileManager.enumerator(
        at: audioDirectory, includingPropertiesForKeys: [.fileSizeKey])
    else {
      return 0
    }

    var totalSize: Int64 = 0
    for case let fileURL as URL in enumerator {
      guard let resourceValues = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
        let fileSize = resourceValues.fileSize
      else {
        continue
      }
      totalSize += Int64(fileSize)
    }

    return totalSize
  }

  /// Formats bytes to human-readable string
  func formatBytes(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useGB, .useMB, .useKB]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
  }

  /// Calculates total audio size (async wrapper)
  func calculateTotalAudioSize() -> Int64 {
    getTotalAudioSize()
  }

  // MARK: - Bulk Delete Operations

  /// Clears all audio files from storage
  func clearAllAudioFiles() {
    do {
      let contents = try fileManager.contentsOfDirectory(at: audioDirectory, includingPropertiesForKeys: nil)
      for fileURL in contents {
        try fileManager.removeItem(at: fileURL)
      }
      logger.info("Cleared all audio files (\(contents.count) files)")
    } catch {
      logger.error("Failed to clear audio files: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Clears all log files from storage
  func clearAllLogFiles() {
    do {
      let contents = try fileManager.contentsOfDirectory(at: logsDirectory, includingPropertiesForKeys: nil)
      for fileURL in contents {
        try fileManager.removeItem(at: fileURL)
      }
      logger.info("Cleared all log files (\(contents.count) files)")
    } catch {
      logger.error("Failed to clear log files: \(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: - Helpers

  private nonisolated static func sanitizeFileName(_ fileName: String) -> String {
    let invalidCharacters = CharacterSet(charactersIn: ":/\\?%*|\"<>")
    return
      fileName
      .components(separatedBy: invalidCharacters)
      .joined(separator: "_")
      .trimmingCharacters(in: .whitespaces)
  }
}
