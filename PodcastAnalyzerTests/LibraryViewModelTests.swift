import Foundation
import SwiftData
import Testing
@testable import PodcastAnalyzer

@MainActor
@Suite(.serialized) struct LibraryViewModelTests {
  private let show = "Library Show \(UUID().uuidString)"
  private let container: ModelContainer
  private let viewModel = LibraryViewModel(modelContext: nil)

  private var context: ModelContext { container.mainContext }

  init() throws {
    let schema = Schema([EpisodeDownloadModel.self, PodcastInfoModel.self, PodcastEpisodeModel.self])
    container = try ModelContainer(
      for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
  }

  private func addRow(_ episode: String, starred: Bool = false) -> EpisodeDownloadModel {
    let row = EpisodeDownloadModel(
      episodeTitle: episode, podcastTitle: show, audioURL: "https://example.com/\(episode).mp3", isStarred: starred)
    context.insert(row)
    return row
  }

  @Test("A change to an episode already in the list reaches its row")
  func changedEpisodeIsReloaded() async throws {
    let row = addRow("One", starred: true)
    try context.save()
    viewModel.setModelContext(context)
    await viewModel.refreshSavedEpisodes()
    #expect(viewModel.savedEpisodes.map(\.isCompleted) == [false])

    row.isCompleted = true
    try context.save()
    await viewModel.refreshSavedEpisodes()
    #expect(viewModel.savedEpisodes.map(\.isCompleted) == [true])
  }
}
