//
//  CarPlaySceneDelegate.swift
//  PodcastAnalyzer
//
//  CarPlay's browse screens: Up Next, followed shows and downloads. Each
//  episode row carries its playback state (iOS 26.4 CPPlayableItem), so
//  CarPlay draws its progress and opens Now Playing itself when it's chosen.
//  Now Playing needs nothing here: CarPlay reads the NowPlaying framework
//  session AudioManager already publishes.
//
//  Needs the com.apple.developer.carplay-audio entitlement. Only the simulator
//  entitlements carry it until Apple grants it to the App ID.
//

#if canImport(CarPlay)
import CarPlay
import CoreMedia
import Nuke
import SwiftData

@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPTabBarTemplateDelegate {
  private var interfaceController: CPInterfaceController?
  private let upNext = CPListTemplate(title: String.appLocalized("Up Next"), sections: [])
  private let shows = CPListTemplate(title: String.appLocalized("Library"), sections: [])
  private let downloads = CPListTemplate(title: String.appLocalized("Downloaded"), sections: [])

  private var context: ModelContext? { AppIntentsModelStore.container?.mainContext }
  private var itemLimit: Int { min(CPListTemplate.maximumItemCount, 100) }

  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didConnect interfaceController: CPInterfaceController
  ) {
    self.interfaceController = interfaceController
    upNext.tabImage = UIImage(systemName: "list.bullet")
    shows.tabImage = UIImage(systemName: "square.stack")
    downloads.tabImage = UIImage(systemName: "arrow.down.circle")
    for list in [upNext, shows, downloads] {
      list.emptyViewTitleVariants = [String.appLocalized("Nothing Here Yet")]
    }
    let tabs = CPTabBarTemplate(templates: [upNext, shows, downloads])
    tabs.delegate = self
    configureNowPlaying()
    reloadUpNext(); reloadShows(); reloadDownloads()
    interfaceController.setRootTemplate(tabs, animated: false, completion: nil)
  }

  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didDisconnectInterfaceController interfaceController: CPInterfaceController
  ) {
    self.interfaceController = nil
  }

  /// Lists are rebuilt when their tab is shown, so they're never staler than
  /// the last tab switch without observing every store change.
  func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
    switch selectedTemplate {
    case upNext: reloadUpNext()
    case shows: reloadShows()
    case downloads: reloadDownloads()
    default: break
    }
  }

  // MARK: - Lists

  /// What's playing, then the queue; topped up with episodes left part-way,
  /// so a short queue still has something to pick.
  private func reloadUpNext() {
    let audio = AudioManager.shared
    var episodes = (audio.currentEpisode.map { [$0] } ?? []) + audio.queue
    var seen = Set(episodes.map(\.id))
    episodes += inProgressEpisodes().filter { seen.insert($0.id).inserted }
    upNext.updateSections([section(episodes)])
  }

  private func reloadShows() {
    guard let context else { return }
    let models = (try? context.fetch(FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.isSubscribed }))) ?? []
    let ordered = models.sorted {
      PodcastRecencyOrder.isOrderedBefore($0.latestEpisodeDate, $0.title, $1.latestEpisodeDate, $1.title)
    }
    let items = ordered.prefix(itemLimit).map { model in
      let item = CPListItem(text: model.title, detailText: nil)
      item.accessoryType = .disclosureIndicator
      loadImage(model.imageURL) { item.setImage($0) }
      item.handler = { [weak self] _, completion in
        self?.pushEpisodes(of: model)
        completion()
      }
      return item
    }
    shows.updateSections([CPListSection(items: Array(items))])
  }

  /// A show's page: its newest episodes under a header with the cover and a
  /// button that plays the newest one.
  private func pushEpisodes(of model: PodcastInfoModel) {
    let info = model.podcastInfo
    let episodes = info.episodes
      .sorted { ($0.pubDate ?? .distantPast) > ($1.pubDate ?? .distantPast) }
      .prefix(itemLimit)
      .compactMap { episode -> PlaybackEpisode? in
        guard let audioURL = episode.audioURL, !audioURL.isEmpty else { return nil }
        return PlaybackEpisode(
          id: EpisodeKeyUtils.makeKey(podcastTitle: model.title, episodeTitle: episode.title),
          title: episode.title, podcastTitle: model.title, audioURL: audioURL,
          imageURL: episode.imageURL ?? info.imageURL,
          episodeDescription: episode.podcastEpisodeDescription,
          pubDate: episode.pubDate, duration: episode.duration, guid: episode.guid
        )
      }
    let list = CPListTemplate(
      title: model.title,
      listHeader: header(title: model.title, newest: episodes.first, image: UIImage(systemName: "mic.fill")),
      sections: [section(episodes, showsPodcast: false)],
      assistantCellConfiguration: nil
    )
    loadImage(model.imageURL) { [weak self, weak list] image in
      list?.listHeader = self?.header(title: model.title, newest: episodes.first, image: image)
    }
    interfaceController?.pushTemplate(list, animated: true, completion: nil)
  }

  private func header(title: String, newest: PlaybackEpisode?, image: UIImage?) -> CPListTemplateDetailsHeader? {
    guard let image else { return nil }
    let buttons = newest.map { episode in
      [CPButton(image: UIImage(systemName: "play.fill") ?? image) { [weak self] _ in self?.play(episode) {} }]
    } ?? []
    return CPListTemplateDetailsHeader(
      thumbnail: CPThumbnailImage(image: image), title: title, subtitle: newest?.title, actionButtons: buttons)
  }

  private func reloadDownloads() {
    var descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { $0.localAudioPath != nil },
      sortBy: [SortDescriptor(\.downloadedDate, order: .reverse)]
    )
    descriptor.fetchLimit = itemLimit
    let models = (try? context?.fetch(descriptor)) ?? []
    downloads.updateSections([section(models.map(Self.playbackEpisode(from:)))])
  }

  private func inProgressEpisodes() -> [PlaybackEpisode] {
    var descriptor = FetchDescriptor<EpisodeDownloadModel>(
      predicate: #Predicate { !$0.isCompleted && $0.lastPlaybackPosition > 0 },
      sortBy: [SortDescriptor(\.lastPlayedDate, order: .reverse)]
    )
    descriptor.fetchLimit = 20
    return ((try? context?.fetch(descriptor)) ?? []).map(Self.playbackEpisode(from:))
  }

  private static func playbackEpisode(from model: EpisodeDownloadModel) -> PlaybackEpisode {
    PlaybackEpisode(
      id: model.id, title: model.episodeTitle, podcastTitle: model.podcastTitle,
      audioURL: model.audioURL, imageURL: model.imageURL, episodeDescription: nil,
      pubDate: model.pubDate, duration: model.duration > 0 ? Int(model.duration) : nil, guid: nil
    )
  }

  /// One fetch for every row's saved position and played state.
  private func savedModels(for episodes: [PlaybackEpisode]) -> [String: EpisodeDownloadModel] {
    let ids = episodes.map(\.id)
    guard let context, !ids.isEmpty else { return [:] }
    let models = (try? context.fetch(FetchDescriptor<EpisodeDownloadModel>(predicate: #Predicate { ids.contains($0.id) }))) ?? []
    return Dictionary(models.map { ($0.id, $0) }) { first, _ in first }
  }

  private func section(_ episodes: [PlaybackEpisode], showsPodcast: Bool = true) -> CPListSection {
    let shown = Array(episodes.prefix(itemLimit))
    let saved = savedModels(for: shown)
    let playingID = AudioManager.shared.currentEpisode?.id
    let items = shown.map { episode in
      let item = CPListItem(text: episode.title, detailText: showsPodcast ? episode.podcastTitle : nil)
      item.isPlaying = episode.id == playingID
      item.playbackConfiguration = playbackConfiguration(for: episode, saved: saved[episode.id])
      loadImage(episode.imageURL) { item.setImage($0) }
      item.handler = { [weak self] _, completion in
        guard let self else { return completion() }
        self.play(episode, then: completion)
      }
      return item
    }
    return CPListSection(items: items)
  }

  /// What CarPlay shows on the row (progress, and a play, pause or replay
  /// action) and that choosing it opens Now Playing.
  private func playbackConfiguration(for episode: PlaybackEpisode, saved: EpisodeDownloadModel?) -> CPPlaybackConfiguration {
    let audio = AudioManager.shared
    let isCurrent = audio.currentEpisode?.id == episode.id
    let action: CPPlaybackConfiguration.Action =
      isCurrent && audio.isPlaying ? .pause : saved?.isCompleted == true ? .replay : .play
    let elapsed = isCurrent ? audio.currentTime : saved?.lastPlaybackPosition ?? 0
    let length = isCurrent && audio.duration > 0 ? audio.duration
      : saved.flatMap { $0.duration > 0 ? $0.duration : nil } ?? episode.duration.map(Double.init) ?? 0
    return CPPlaybackConfiguration(
      preferredPresentation: .audio, playbackAction: action,
      elapsedTime: CMTime(seconds: elapsed, preferredTimescale: 600),
      duration: CMTime(seconds: length, preferredTimescale: 600)
    )
  }

  // MARK: - Playback

  /// Does what the row's playback action says: pause the playing episode,
  /// resume a paused one, or start another from where it was left.
  ///
  /// CarPlay keeps the chosen row highlighted with a spinner until
  /// `completion` runs, so it runs once audio is actually playing.
  private func play(_ episode: PlaybackEpisode, then completion: @escaping () -> Void) {
    let audio = AudioManager.shared
    if audio.currentEpisode?.id == episode.id {
      if audio.isPlaying { audio.pause() } else { audio.resume() }
      return completion()
    }
    let saved = PlaybackStateCoordinator.shared?.episodeModel(for: episode)
    let start = saved.map { $0.isCompleted ? 0 : $0.lastPlaybackPosition } ?? 0
    audio.play(
      episode: episode, audioURL: episode.audioURL, startTime: start,
      imageURL: episode.imageURL, useDefaultSpeed: start == 0
    )
    Task {
      // ponytail: 0.2s poll with a 10s ceiling; observe AudioManager if it needs to be tighter.
      var waited = 0
      while !(audio.isPlaying && !audio.isBuffering), waited < 50 {
        try? await Task.sleep(for: .milliseconds(200))
        waited += 1
      }
      completion()
    }
  }

  /// Podcasts are listened to at speed, so the car gets the rate button.
  private func configureNowPlaying() {
    let rate = CPNowPlayingPlaybackRateButton { _ in
      let audio = AudioManager.shared
      let speeds = Formatters.playbackSpeeds
      audio.setPlaybackRate(speeds.first { $0 > audio.playbackRate + 0.01 } ?? speeds[0])
    }
    CPNowPlayingTemplate.shared.updateNowPlayingButtons([rate])
  }

  private func loadImage(_ urlString: String?, apply: @escaping (UIImage) -> Void) {
    guard let urlString, !urlString.isEmpty,
          let url = URL(string: AppleArtworkURL.canonical(urlString)) else { return }
    let request = ImageRequest(url: url, processors: [
      ImageProcessors.Resize(size: CPListItem.maximumImageSize, unit: .points, contentMode: .aspectFill, crop: true)
    ])
    Task {
      if let image = try? await ImagePipeline.shared.image(for: request) { apply(image) }
    }
  }
}
#endif
