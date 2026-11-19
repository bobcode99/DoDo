import SwiftData
import SwiftUI

struct ShowActionsSheet: View {
  let show: WatchShow

  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var modelContext
  @State private var session = WatchSessionManager.shared
  @Query private var subscriptions: [SubscribedPodcastModel]

  init(show: WatchShow) {
    self.show = show
    let rssUrl = show.rssUrl
    _subscriptions = Query(filter: #Predicate<SubscribedPodcastModel> { $0.rssUrl == rssUrl })
  }

  private var episodeCount: Binding<Int> {
    Binding(
      get: { session.library.showEpisodeCounts[show.rssUrl] ?? 0 },
      set: { session.setEpisodeCount($0, rssUrl: show.rssUrl) }
    )
  }

  var body: some View {
    NavigationStack {
      List {
        Text(show.title)
          .font(.headline)
          .lineLimit(2)
          .listRowBackground(Color.clear)

        if subscriptions.isEmpty {
          Button(action: subscribe) {
            ActionLabel("Subscribe", systemImage: "plus.circle")
          }
        } else {
          Button(role: .destructive, action: unsubscribe) {
            ActionLabel("Unsubscribe", systemImage: "minus.circle")
          }

          Picker(selection: episodeCount) {
            ForEach(WatchLibrarySnapshot.episodeCountChoices, id: \.self) { count in
              (count == 0 ? Text("Off") : Text("^[\(count) Episode](inflect: true)")).tag(count)
            }
          } label: {
            Label("Auto-Download to Watch", systemImage: "arrow.down.circle")
          }
        }
      }
    }
  }

  private func subscribe() {
    modelContext.insert(
      SubscribedPodcastModel(rssUrl: show.rssUrl, title: show.title, imageURL: show.imageURL))
    try? modelContext.save()
    dismiss()
  }

  private func unsubscribe() {
    subscriptions.forEach(modelContext.delete)
    try? modelContext.save()
    session.send(.unsubscribe(rssUrl: show.rssUrl))
    dismiss()
  }
}
