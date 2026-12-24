import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite(.serialized) struct LibraryViewModelTests {
  private let show = "Library Show \(UUID().uuidString)"
  private let container: ModelContainer
  private let viewModel = LibraryViewModel()
  /// The view model's first load can outlive its test, and SwiftData traps
  /// when a context is used after its container is gone.
  private static var retainedStores: [ModelContainer] = []

  private var context: ModelContext { container.mainContext }

  init() throws {
    let schema = Schema([EpisodeDownloadModel.self, PodcastInfoModel.self, PodcastEpisodeModel.self])
    container = try ModelContainer(
      for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
    Self.retainedStores.append(container)
  }

  private func addRow(_ episode: String, starred: Bool = false) -> EpisodeDownloadModel {
    let row = EpisodeDownloadModel(
      episodeTitle: episode, podcastTitle: show, audioURL: "https://example.com/\(episode).mp3", isStarred: starred)
    context.insert(row)
    return row
  }

  private func feed(_ episodes: [String]) -> PodcastInfo {
    PodcastInfo(
      title: show, description: nil,
      episodes: episodes.enumerated().map { index, title in
        PodcastEpisodeInfo(
          title: title, pubDate: Date(timeIntervalSince1970: Double(episodes.count - index) * 86_400),
          audioURL: "https://example.com/\(title).mp3", guid: title)
      },
      rssUrl: "https://example.com/\(show).xml", imageURL: "https://example.com/a.jpg", language: "zh-tw")
  }

  @Test("A change to an episode already in the list reaches its row")
  func changedEpisodeIsReloaded() async throws {
    let row = addRow("One", starred: true)
    try context.save()
    viewModel.setModelContext(context)
    viewModel.refreshSavedEpisodes()
    #expect(viewModel.savedEpisodes.map(\.isCompleted) == [false])

    row.isCompleted = true
    try context.save()
    viewModel.refreshSavedEpisodes()
    #expect(viewModel.savedEpisodes.map(\.isCompleted) == [true])
  }

  @Test("A new episode reaches Latest when the set of shows is unchanged")
  func latestPicksUpANewEpisode() async throws {
    let podcast = context.insertPodcast(feed(["One"]))
    try context.save()
    viewModel.setModelContext(context)
    viewModel.refreshLatestEpisodesIfNeeded()
    #expect(viewModel.latestEpisodes.map(\.episodeInfo.title) == ["One"])

    _ = try podcast.mergeFeed(feed(["Two", "One"]), preservedKeys: [])
    try context.save()
    viewModel.refreshLatestEpisodesIfNeeded()
    #expect(viewModel.latestEpisodes.map(\.episodeInfo.title) == ["Two", "One"])

    podcast.isSubscribed = false
    try context.save()
    viewModel.refreshLatestEpisodesIfNeeded()
    #expect(viewModel.latestEpisodes.isEmpty)
  }

  @Test("The downloading list follows the download states")
  func downloadingListFollowsStates() {
    let manager = DownloadManager.shared
    let keys = ["B", "A", "Done"].map { EpisodeKeyUtils.makeKey(podcastTitle: show, episodeTitle: $0) }
    defer { keys.forEach { manager.downloadStates[$0] = nil } }
    func titles() -> [String] {
      viewModel.downloadingEpisodes.filter { $0.podcastTitle == show }.map(\.episodeTitle)
    }

    manager.downloadStates[keys[0]] = .downloading(progress: 0)
    manager.downloadStates[keys[1]] = .downloading(progress: 0.5)
    manager.downloadStates[keys[2]] = .downloaded(localPath: "/tmp/done.mp3")
    #expect(titles() == ["A", "B"])

    manager.downloadStates[keys[1]] = .failed(error: "x")
    #expect(titles() == ["B"])
  }

  @Test("An audio file no row claims comes back as one download")
  func unmatchedFileIsRecovered() async throws {
    context.insertPodcast(feed(["Two", "One"]), isSubscribed: false)
    try context.save()
    let source = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(repeating: 1, count: 32).write(to: source)
    let file = try FileStorageManager.saveAudioFile(
      from: source, episodeTitle: "One", podcastTitle: show, fileExtension: "mp3")
    defer { try? FileManager.default.removeItem(at: file) }

    // The first load starts a scan of its own; only one may add the row.
    viewModel.setModelContext(context)
    async let first: Void = viewModel.refreshDownloadedEpisodes()
    async let second: Void = viewModel.refreshDownloadedEpisodes()
    _ = await (first, second)

    let rows = try context.fetch(FetchDescriptor<EpisodeDownloadModel>())
    #expect(rows.map(\.episodeTitle) == ["One"])
    #expect(viewModel.downloadedEpisodes.map(\.episodeInfo.title) == ["One"])
  }

  @Test("Saved keeps an episode whose show is gone or whose feed dropped it")
  func savedEpisodeOutlivesItsShow() async throws {
    let podcast = context.insertPodcast(feed(["Listed"]))
    _ = addRow("Listed", starred: true)
    _ = addRow("Dropped", starred: true)
    try context.save()
    viewModel.setModelContext(context)
    await viewModel.refreshDownloadedEpisodes()
    viewModel.refreshSavedEpisodes()
    #expect(Set(viewModel.savedEpisodes.map(\.episodeInfo.title)) == ["Listed", "Dropped"])
    #expect(viewModel.savedEpisodes.allSatisfy { $0.imageURL == "https://example.com/a.jpg" })

    context.deletePodcast(podcast)
    try context.save()
    viewModel.refreshData()
    #expect(Set(viewModel.savedEpisodes.compactMap(\.episodeInfo.audioURL))
      == ["https://example.com/Listed.mp3", "https://example.com/Dropped.mp3"])
  }
}
