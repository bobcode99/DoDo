//
//  CategoryBrowseSection.swift
//  PodcastAnalyzer
//
//  Home's "Browse by Category": Apple's podcast categories as chips, each
//  opening that category's chart for the selected region.
//

import SwiftData
import SwiftUI

/// Apple's top-level podcast categories (genre 26's children), by id.
struct PodcastGenre: Hashable, Identifiable {
  let id: Int
  /// Its key is the English name feeds put in `itunes:category`.
  let name: LocalizedStringResource
  let symbol: String
  /// Tints the Mac tile, so categories read apart at a glance.
  let tint: Color

  static func == (lhs: PodcastGenre, rhs: PodcastGenre) -> Bool { lhs.id == rhs.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }

  static let all: [PodcastGenre] = [
    PodcastGenre(id: 1321, name: "Business", symbol: "chart.line.uptrend.xyaxis", tint: .green),
    PodcastGenre(id: 1489, name: "News", symbol: "newspaper", tint: .red),
    PodcastGenre(id: 1318, name: "Technology", symbol: "cpu", tint: .blue),
    PodcastGenre(id: 1303, name: "Comedy", symbol: "face.smiling", tint: .orange),
    PodcastGenre(id: 1324, name: "Society & Culture", symbol: "person.3", tint: .purple),
    PodcastGenre(id: 1304, name: "Education", symbol: "graduationcap", tint: .teal),
    PodcastGenre(id: 1512, name: "Health & Fitness", symbol: "heart", tint: .pink),
    PodcastGenre(id: 1488, name: "True Crime", symbol: "magnifyingglass", tint: .gray),
    PodcastGenre(id: 1487, name: "History", symbol: "building.columns", tint: .brown),
    PodcastGenre(id: 1533, name: "Science", symbol: "atom", tint: .cyan),
    PodcastGenre(id: 1545, name: "Sports", symbol: "sportscourt", tint: .orange),
    PodcastGenre(id: 1309, name: "TV & Film", symbol: "tv", tint: .indigo),
    PodcastGenre(id: 1310, name: "Music", symbol: "music.note", tint: .pink),
    PodcastGenre(id: 1301, name: "Arts", symbol: "paintpalette", tint: .mint),
    PodcastGenre(id: 1502, name: "Leisure", symbol: "gamecontroller", tint: .yellow),
    PodcastGenre(id: 1305, name: "Kids & Family", symbol: "figure.2.and.child.holdinghands", tint: .yellow),
    PodcastGenre(id: 1483, name: "Fiction", symbol: "book", tint: .indigo),
    PodcastGenre(id: 1314, name: "Religion & Spirituality", symbol: "sparkles", tint: .purple),
    PodcastGenre(id: 1511, name: "Government", symbol: "building.2", tint: .gray),
  ]
}

extension PodcastGenre {
  /// Matched on the first word, so pre-2019 names such as "Sports &
  /// Recreation" or "Health" still find their category.
  static func matching(feedCategory: String) -> PodcastGenre? {
    guard let word = feedCategory.split(separator: " ").first?.lowercased() else { return nil }
    return all.first { $0.name.key.split(separator: " ").first?.lowercased() == word }
  }

  /// Fetches this category's chart and saves it for when the network fails.
  func fetchChart(region: String) async throws -> [AppleRSSPodcast] {
    let chart = try await ApplePodcastService().fetchCategoryChart(region: region, genreID: id)
    DiscoveryCacheStore.saveCategoryChart(chart, genreID: id, region: region)
    return chart
  }
}

/// Ranks categories by time listened: a finished episode counts its length,
/// one in progress counts up to where it stopped.
enum ListeningCategories {
  /// `episodes` is every saved episode row, which Up Next has already fetched.
  static func top(_ limit: Int, from episodes: [EpisodeDownloadModel], in context: ModelContext) -> [PodcastGenre] {
    var shows = FetchDescriptor<PodcastInfoModel>(predicate: #Predicate { $0.feedCategory != nil })
    shows.propertiesToFetch = [\.title, \.feedCategory]
    var genreByShow: [String: PodcastGenre] = [:]
    for show in (try? context.fetch(shows)) ?? [] {
      if let genre = show.feedCategory.flatMap(PodcastGenre.matching) { genreByShow[show.title] = genre }
    }
    guard !genreByShow.isEmpty else { return [] }

    var seconds: [PodcastGenre: Double] = [:]
    for episode in episodes where episode.lastPlayedDate != nil {
      guard let genre = genreByShow[episode.podcastTitle] else { continue }
      seconds[genre, default: 0] += episode.isCompleted ? episode.duration : episode.lastPlaybackPosition
    }
    return seconds.filter { $0.value > 0 }
      .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.id < $1.key.id }
      .prefix(limit)
      .map(\.key)
  }
}

/// How many "Based on your listening" rows Home shows; 0 hides them.
enum TopCategoryCount {
  static let storageKey = "topCategoryCount"
  static let most = 5
  static let options = Array(0...most)
}

/// Home's rows for the most listened categories: each category's chart minus
/// the shows already followed, so the row suggests something new.
struct TopCategoriesSection: View {
  let viewModel: HomeViewModel
  var inset: CGFloat = 16
  @AppStorage(TopCategoryCount.storageKey) private var count = 3
  /// Up Next's setting: both rows are carousels of cover cards.
  @AppStorage(UpNextCardSize.storageKey) private var cardSizeRaw = UpNextCardSize.standard.rawValue

  var body: some View {
    let cardWidth = (UpNextCardSize(rawValue: cardSizeRaw) ?? .standard).width
    // Only shown rows exist, so a hidden row never fetches its chart.
    ForEach(viewModel.topCategories.prefix(count)) { genre in
      TopCategoryRow(genre: genre, viewModel: viewModel, inset: inset, cardWidth: cardWidth)
    }
  }
}

private struct TopCategoryRow: View {
  let genre: PodcastGenre
  let viewModel: HomeViewModel
  let inset: CGFloat
  let cardWidth: CGFloat
  /// nil while the first load runs; empty once a load failed with nothing saved.
  @State private var chart: [AppleRSSPodcast]?
  @State private var chartRegion: String?
  @State private var loadedKey: String?

  /// Refetched when the region changes and whenever Popular Shows refreshes
  /// (pull to refresh, back online), so the rows never need their own triggers.
  private var loadKey: String {
    "\(viewModel.selectedRegion)|\(viewModel.popularShowsFetchedAt?.timeIntervalSince1970 ?? 0)"
  }

  var body: some View {
    // Filtered here, not when loaded, so a show followed from this row drops out on return.
    let shows = chart.map { Array($0.lazy.filter { !viewModel.isAlreadySubscribed($0) }.prefix(20)) }
    VStack(alignment: .leading, spacing: 12) {
      // Hidden, not an error state: the row is a suggestion, so with no chart
      // (offline on first launch, or every show already followed) it just isn't there.
      if shows?.isEmpty != true {
        header
        if let shows {
          carousel(shows)
        } else {
          ProgressView().frame(maxWidth: .infinity, minHeight: cardWidth + 50)
        }
      }
    }
    .task(id: loadKey) {
      let key = loadKey
      let region = viewModel.selectedRegion
      guard loadedKey != key else { return }
      // The saved chart shows at once and stays if the network fails.
      let saved = DiscoveryCacheStore.loadCategoryChart(genreID: genre.id, region: region)
      if chartRegion != region {
        chart = saved
        chartRegion = region
      }
      do {
        chart = try await genre.fetchChart(region: region)
        loadedKey = key
      } catch {
        // A load cut short by leaving Home runs again on return.
        if !Task.isCancelled, chart == nil { chart = [] }
      }
    }
  }

  private var header: some View {
    NavigationLink(value: CategoryChartRoute(genre: genre)) {
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          Text(genre.name)
            .font(.title2)
            .bold()
          Image(systemName: "chevron.forward")
            .font(.title3.weight(.semibold))
            .foregroundStyle(.secondary)
        }
        Text("Based on your listening")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .padding(.horizontal, inset)
  }

  private func carousel(_ shows: [AppleRSSPodcast]) -> some View {
    ScrollView(.horizontal) {
      LazyHStack(alignment: .top, spacing: 12) {
        ForEach(shows, id: \.id) { podcast in
          NavigationLink(value: podcast) {
            VStack(alignment: .leading, spacing: 4) {
              CachedArtworkImage(urlString: podcast.safeArtworkUrl, size: cardWidth, cornerRadius: 10)
              Text(podcast.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
              Text(podcast.artistName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(width: cardWidth, alignment: .leading)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, inset)
    }
    .scrollIndicators(.never)
  }
}

/// The categories hidden from Browse by Category in Settings, stored as
/// comma-separated ids so `@AppStorage` can hold them.
enum HiddenCategories {
  static let key = "hiddenCategoryIDs"

  static func ids(_ raw: String) -> Set<Int> {
    Set(raw.split(separator: ",").compactMap { Int($0) })
  }

  static func raw(_ ids: Set<Int>) -> String {
    ids.sorted().map(String.init).joined(separator: ",")
  }

  static func visible(_ raw: String) -> [PodcastGenre] {
    let hidden = ids(raw)
    return PodcastGenre.all.filter { !hidden.contains($0.id) }
  }
}

struct CategoryChartRoute: Hashable {
  let genre: PodcastGenre
}

struct CategoryBrowseSection: View {
  @AppStorage(HiddenCategories.key) private var hiddenRaw = ""

  var body: some View {
    let genres = HiddenCategories.visible(hiddenRaw)
    if !genres.isEmpty {
      section(genres)
    }
  }

  private func section(_ genres: [PodcastGenre]) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Browse by Category")
        .font(.title2)
        .bold()
        .padding(.horizontal)

      ScrollView(.horizontal) {
        HStack(spacing: 8) {
          ForEach(genres) { genre in
            NavigationLink(value: CategoryChartRoute(genre: genre)) {
              Label(genre.name, systemImage: genre.symbol)
                .font(.subheadline)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.fill.tertiary, in: .capsule)
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal)
      }
      .scrollIndicators(.hidden)
    }
  }
}

/// One category's chart. Fetched when shown, not kept: categories are browsed
/// occasionally, and the region can change between visits.
struct CategoryChartView: View {
  let genre: PodcastGenre
  var viewModel: HomeViewModel

  @State private var podcasts: [AppleRSSPodcast]?
  @State private var subscribeError: String?

  var body: some View {
    ScrollView {
      if let podcasts, !podcasts.isEmpty {
        LazyVStack(spacing: 0) {
          ForEach(podcasts.enumerated(), id: \.element.id) { index, podcast in
            TopPodcastRow(
              podcast: podcast,
              rank: index + 1,
              isSubscribed: viewModel.isAlreadySubscribed(podcast),
              onSubscribe: { subscribe(to: podcast) }
            )
          }
        }
        .padding(.horizontal)
      } else if podcasts == nil {
        ProgressView()
          .padding(.top, 48)
      } else {
        ContentUnavailableView(
          "Couldn't load this chart.",
          systemImage: viewModel.isOffline ? "wifi.slash" : "chart.bar"
        )
        .padding(.top, 48)
      }
    }
    .navigationTitle(genre.name)
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .task(id: viewModel.selectedRegion) {
      let region = viewModel.selectedRegion
      podcasts = DiscoveryCacheStore.loadCategoryChart(genreID: genre.id, region: region)
      do {
        podcasts = try await genre.fetchChart(region: region)
      } catch {
        if !Task.isCancelled, podcasts == nil { podcasts = [] }
      }
    }
    .alert("Subscription Failed", item: $subscribeError) { _ in
      Button("OK", role: .cancel) {}
    } message: { message in
      Text(message)
    }
  }

  private func subscribe(to podcast: AppleRSSPodcast) {
    Task {
      do {
        try await viewModel.subscribe(to: podcast)
      } catch {
        subscribeError = error.localizedDescription
      }
    }
  }
}

// MARK: - Settings

/// One switch per category, for Settings on iPhone and Mac.
struct CategoryVisibilityList: View {
  @AppStorage(HiddenCategories.key) private var hiddenRaw = ""

  var body: some View {
    ForEach(PodcastGenre.all) { genre in
      Toggle(isOn: isShown(genre)) {
        Label(genre.name, systemImage: genre.symbol)
      }
    }
  }

  private func isShown(_ genre: PodcastGenre) -> Binding<Bool> {
    Binding(
      get: { !HiddenCategories.ids(hiddenRaw).contains(genre.id) },
      set: { shown in
        var hidden = HiddenCategories.ids(hiddenRaw)
        if shown { hidden.remove(genre.id) } else { hidden.insert(genre.id) }
        hiddenRaw = HiddenCategories.raw(hidden)
      }
    )
  }
}

/// "12 of 19 shown", beside the setting's row.
struct CategoryShownCount: View {
  @AppStorage(HiddenCategories.key) private var hiddenRaw = ""

  var body: some View {
    Text("\(HiddenCategories.visible(hiddenRaw).count) of \(PodcastGenre.all.count) shown")
      .foregroundStyle(.secondary)
  }
}

/// iPhone: its own page, from Appearance › Home Screen.
struct CategoryVisibilityScreen: View {
  var body: some View {
    Form {
      Section {
        CategoryVisibilityList()
      } footer: {
        Text("Choose which categories appear under Browse by Category on Home.")
      }
    }
    .navigationTitle("Categories")
  }
}
