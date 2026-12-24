//
//  QueueSheet.swift
//  PodcastAnalyzer
//
//  The queue, opened from the expanded player.
//

#if os(iOS)
import SwiftUI

struct QueueSheet: View {
  let viewModel: ExpandedPlayerViewModel

  @Environment(\.dismiss) private var dismiss
  @State private var editMode: EditMode = .inactive

  var body: some View {
    NavigationStack {
      List {
        ForEach(viewModel.queue.enumerated(), id: \.element.id) { index, episode in
          Button {
            // A tap meant for a row's edit controls must not start playback.
            guard !editMode.isEditing else { return }
            viewModel.skipToQueueItem(at: index)
            dismiss()
          } label: {
            QueueRow(episode: episode)
          }
          .buttonStyle(.plain)
        }
        .onMove(perform: viewModel.moveInQueue)
        .onDelete(perform: viewModel.removeFromQueue(atOffsets:))
      }
      .listStyle(.plain)
      .overlay {
        if viewModel.queue.isEmpty {
          ContentUnavailableView(
            "Queue is empty",
            systemImage: "list.bullet",
            description: Text("Add episodes using 'Play Next'")
          )
        }
      }
      .navigationTitle("Queue")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if !viewModel.queue.isEmpty {
          EditButton()
        }
      }
      .environment(\.editMode, $editMode)
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }
}

private struct QueueRow: View {
  let episode: PlaybackEpisode

  var body: some View {
    HStack(spacing: 12) {
      CachedArtworkImage(urlString: episode.imageURL, size: 44)

      VStack(alignment: .leading, spacing: 2) {
        Text(episode.title)
          .font(.subheadline)
          .lineLimit(2)
        Text(episode.podcastTitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(.rect)
  }
}
#endif
