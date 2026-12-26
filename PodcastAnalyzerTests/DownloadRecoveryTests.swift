import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite(.serialized) struct DownloadRecoveryTests {
  private let show = "Recovery Show \(UUID().uuidString)"

  private func makeContainer() throws -> ModelContainer {
    let schema = Schema([EpisodeDownloadModel.self, PodcastInfoModel.self, PodcastEpisodeModel.self])
    return try ModelContainer(
      for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
  }

  private func withContainer(_ body: (DownloadManager, ModelContainer) throws -> Void) throws {
    let container = try makeContainer()
    let manager = DownloadManager.shared
    let previous = manager.modelContainer
    manager.modelContainer = container
    defer { manager.modelContainer = previous }
    try body(manager, container)
  }

  private func info(_ episode: String, requestedByUser: Bool = true) -> DownloadTaskInfo {
    DownloadTaskInfo(
      podcastTitle: show, episodeTitle: episode, language: "en", requestedByUser: requestedByUser)
  }

  private func savedFile(_ episode: String) throws -> URL {
    let source = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(repeating: 1, count: 32).write(to: source)
    return try FileStorageManager.saveAudioFile(
      from: source, episodeTitle: episode, podcastTitle: show, fileExtension: "mp3")
  }

  private func rows(_ container: ModelContainer) throws -> [EpisodeDownloadModel] {
    try container.mainContext.fetch(FetchDescriptor<EpisodeDownloadModel>())
  }

  @Test func taskDescriptionRoundTrips() {
    var original = info("Ep")
    original.transcriptURL = "https://example.com/a.vtt"
    #expect(DownloadTaskInfo(taskDescription: original.taskDescription) == original)
    #expect(DownloadTaskInfo(taskDescription: nil) == nil)
  }

  @Test("A transfer finishing after a relaunch is filed from its description alone")
  func finishedDownloadIsFiled() throws {
    try withContainer { manager, container in
      let row = EpisodeDownloadModel(episodeTitle: "Ep", podcastTitle: show, audioURL: "")
      row.isAutoDownloaded = true
      container.mainContext.insert(row)
      let file = try savedFile("Ep")
      defer { manager.deleteDownload(episodeTitle: "Ep", podcastTitle: show) }

      manager.handle(.finished(info("Ep"), file: file, audioURL: URL(string: "https://example.com/e.mp3")))

      let stored = try #require(try rows(container).first)
      #expect(stored.localAudioPath == file.path)
      #expect(stored.isAutoDownloaded)
      #expect(manager.downloadStates[info("Ep").episodeKey] == .downloaded(localPath: file.path))
    }
  }

  @Test func cancelledDownloadDoesNotComeBack() throws {
    try withContainer { manager, container in
      manager.cancelDownload(episodeTitle: "Gone", podcastTitle: show)
      let file = try savedFile("Gone")

      manager.handle(.finished(info("Gone"), file: file, audioURL: nil))

      #expect(try rows(container).isEmpty)
      #expect(!FileManager.default.fileExists(atPath: file.path))
    }
  }

  @Test func deletingClearsTheStoredPath() throws {
    try withContainer { manager, container in
      let file = try savedFile("Del")
      let row = EpisodeDownloadModel(
        episodeTitle: "Del", podcastTitle: show, audioURL: "", localAudioPath: file.path)
      container.mainContext.insert(row)

      manager.deleteDownload(episodeTitle: "Del", podcastTitle: show)

      #expect(row.localAudioPath == nil)
      #expect(!FileManager.default.fileExists(atPath: file.path))
    }
  }

  @Test("Only downloads the user asked for raise an alert")
  func failureAlert() throws {
    try withContainer { manager, _ in
      var messages: [String] = []
      let title = show
      let token = NotificationCenter.default.addObserver(forName: .downloadFailed, object: nil, queue: nil) { note in
        guard let message = note.userInfo?["message"] as? String, message.contains(title) else { return }
        MainActor.assumeIsolated { messages.append(message) }
      }
      defer { NotificationCenter.default.removeObserver(token) }

      manager.handle(.failed(info(title + " auto", requestedByUser: false), .system("x"), taskID: nil))
      #expect(messages.isEmpty)
      manager.handle(.failed(info(title + " mine"), .system("x"), taskID: nil))
      #expect(messages.count == 1)
    }
  }

  @Test func longTitleCanBeSavedFoundAndDeleted() throws {
    let long = String(repeating: "長", count: 120)
    let file = try savedFile(long)
    #expect(file.lastPathComponent.utf8.count <= 255)
    #expect(FileStorageManager.existingAudioFile(episodeTitle: long, podcastTitle: show) == file)
    try FileStorageManager.deleteAudioFile(episodeTitle: long, podcastTitle: show)
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test func shortNamesAreUnchangedAndLongOnesStayDistinct() {
    #expect(FileStorageManager.audioBaseName(podcast: "A/B", episode: "C: D") == "A_B_C_ D")
    let long = String(repeating: "長", count: 120)
    #expect(FileStorageManager.audioBaseName(podcast: "P", episode: long + "1")
      != FileStorageManager.audioBaseName(podcast: "P", episode: long + "2"))
  }

  @Test func orphanFileIsMatchedToItsShow() {
    let name = FileStorageManager.audioBaseName(podcast: "My Show", episode: "One").lowercased()
    #expect(FileStorageManager.audioFile(name, mayBelongTo: "My Show"))
    #expect(!FileStorageManager.audioFile(name, mayBelongTo: "Other"))
    let longShow = String(repeating: "節", count: 120)
    let cut = FileStorageManager.audioBaseName(podcast: longShow, episode: "One").lowercased()
    #expect(FileStorageManager.audioFile(cut, mayBelongTo: longShow))
  }

  @Test func audioDirectoryIsNotBackedUp() throws {
    try FileStorageManager.prepareAudioDirectory()
    let values = try FileStorageManager.platformAudioDirectory().resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }
}
