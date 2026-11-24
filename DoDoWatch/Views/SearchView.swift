import SwiftUI

struct SearchView: View {
  @State private var term = ""
  @State private var results: [WatchShow] = []
  @State private var phase = Phase.idle
  /// Cancelled on each submit, or a slow earlier search lands over a newer one.
  @State private var searchTask: Task<Void, Never>?

  private enum Phase { case idle, searching, done, failed }

  var body: some View {
    List {
      switch phase {
      case .idle:
        Text("Search by show name.")
          .foregroundStyle(.secondary)
      case .searching:
        ProgressView()
          .frame(maxWidth: .infinity)
      case .failed:
        ContentUnavailableView(
          "Couldn't Search",
          systemImage: "wifi.exclamationmark",
          description: Text("Check your connection and try again.")
        )
      case .done where results.isEmpty:
        ContentUnavailableView.search(text: term)
      case .done:
        ForEach(results, id: \.rssUrl) { show in
          NavigationLink(value: WatchRoute.show(show)) {
            HStack(spacing: 10) {
              WatchArtwork(urlString: show.imageURL, size: 40)
              Text(show.title)
                .lineLimit(2)
            }
          }
        }
      }
    }
    .navigationTitle("Search")
    .toolbarTitleDisplayMode(.large)
    .searchable(text: $term, prompt: Text("Shows"))
    .onSubmit(of: .search) {
      searchTask?.cancel()
      searchTask = Task { await search() }
    }
    .nowPlayingToolbar()
  }

  private func search() async {
    let query = term.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else { return }
    phase = .searching
    do {
      let found = try await ShowSearch.shows(matching: query)
      guard !Task.isCancelled else { return }
      results = found
      phase = .done
    } catch {
      guard !Task.isCancelled else { return }
      phase = .failed
    }
  }
}

private enum ShowSearch {
  private struct Response: Decodable {
    struct Result: Decodable {
      let collectionName: String?
      let feedUrl: String?
      let artworkUrl600: String?
      let artworkUrl100: String?
    }
    let results: [Result]
  }

  static func shows(matching term: String) async throws -> [WatchShow] {
    var components = URLComponents()
    components.scheme = "https"
    components.host = "itunes.apple.com"
    components.path = "/search"
    components.queryItems = [
      URLQueryItem(name: "media", value: "podcast"),
      URLQueryItem(name: "entity", value: "podcast"),
      URLQueryItem(name: "limit", value: "15"),
      URLQueryItem(name: "term", value: term),
      URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US"),
    ]
    guard let url = components.url else { return [] }
    let (data, _) = try await URLSession.shared.data(from: url)
    return try JSONDecoder().decode(Response.self, from: data).results.compactMap { result in
      guard let feed = result.feedUrl, let title = result.collectionName else { return nil }
      return WatchShow(rssUrl: feed, title: title, imageURL: result.artworkUrl600 ?? result.artworkUrl100 ?? "")
    }
  }
}
