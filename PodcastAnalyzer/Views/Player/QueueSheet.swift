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
  @AppStorage(Constants.musicInQueueKey) private var isMusicInQueue = false

  var body: some View {
    NavigationStack {
      List {
        ForEach(viewModel.queue.enumerated(), id: \.element.id) { index, item in
          Button {
            // A tap meant for a row's edit controls must not start playback.
            guard !editMode.isEditing else { return }
            if viewModel.skipToQueueItem(at: index) { dismiss() }
          } label: {
            QueueRow(item: item)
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
        if isMusicInQueue {
          ToolbarItem(placement: .topBarLeading) { AddMusicButton() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          if !viewModel.queue.isEmpty { EditButton() }
        }
      }
      .environment(\.editMode, $editMode)
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }
}

private struct QueueRow: View {
  let item: QueueItem

  var body: some View {
    HStack(spacing: 12) {
      switch item {
      case .episode(let episode):
        CachedArtworkImage(urlString: episode.imageURL, size: 44)
      case .song(let song):
        SongArtwork(song: song)
          .frame(width: 44, height: 44)
          .clipShape(.rect(cornerRadius: 8))
      }

      VStack(alignment: .leading, spacing: 2) {
        Text(item.title)
          .font(.subheadline)
          .lineLimit(2)
        subtitle
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(.rect)
  }

  private var subtitle: Text {
    if case .song = item { Text("Song · \(item.subtitle)") } else { Text(item.subtitle) }
  }
}
#endif
