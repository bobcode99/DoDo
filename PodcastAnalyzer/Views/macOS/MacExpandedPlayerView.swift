//
//  MacExpandedPlayerView.swift
//  PodcastAnalyzer
//
//  Full-window expanded player — Apple Podcasts style two-column layout
//

#if os(macOS)
import SwiftData
import SwiftUI

struct MacExpandedPlayerView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var modelContext
  @State private var viewModel = ExpandedPlayerViewModel()

  /// Closes the player and pushes a page in the main window.
  var onOpen: (any Hashable) -> Void = { _ in }

  var body: some View {
    ZStack {
      Color(.clear)
        .background(.background)
        .ignoresSafeArea()

      HStack(spacing: 0) {
        // Left panel — artwork + controls
        leftPanel
          .frame(maxWidth: .infinity)
          .padding(32)

        Divider()

        // Right panel — queue
        rightPanel
          .frame(width: 340)
      }
    }
    .frame(minWidth: 800, minHeight: 560)
    .onAppear {
      viewModel.setModelContext(modelContext)
    }
    .onDisappear {
      viewModel.cleanup()
    }
    .onChange(of: viewModel.currentEpisode?.id) {
      viewModel.checkEpisodeChange()
    }
  }

  // MARK: - Left Panel

  private var leftPanel: some View {
    VStack(spacing: 0) {
      // Top toolbar
      HStack {
        Button(action: { dismiss() }) {
          Label("Close Player", systemImage: "chevron.down")
            .labelStyle(.iconOnly)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.escape, modifiers: [])
        .help("Close player")

        Spacer()

        // More menu
        if viewModel.currentEpisode != nil {
          MacPlayerMoreMenu(viewModel: viewModel, onOpen: onOpen)
        }
      }

      Spacer()

      // Artwork
      if let episode = viewModel.currentEpisode {
        CachedArtworkImage(urlString: episode.imageURL, size: 280, cornerRadius: 16)
          .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
      }

      // Episode info
      VStack(spacing: 6) {
        if let date = viewModel.episodeDate {
          Text(date, format: .dateTime.month(.wide).day().year())
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        Text(viewModel.episodeTitle)
          .font(.title3)
          .bold()
          .lineLimit(2)
          .multilineTextAlignment(.center)

        Text(viewModel.podcastTitle)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      .padding(.top, 20)

      PlayerScrubberBar(viewModel: viewModel)
        .padding(.top, 16)

      // Playback controls (shared with iOS via PlayerControlsView)
      PlayerControlsView(viewModel: viewModel, style: .expanded)
        .padding(.top, 20)

      Spacer()
    }
  }

  // MARK: - Right Panel (Queue)

  private var rightPanel: some View {
    VStack(spacing: 0) {
      // Header
      HStack {
        Text("Queue")
          .font(.headline)
        Spacer()
        Text("\(viewModel.queue.count)")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)

      Divider()

      if viewModel.queue.isEmpty {
        ContentUnavailableView(
          "Queue Empty",
          systemImage: "list.bullet",
          description: Text("Episodes you add to queue will appear here")
        )
      } else {
        List {
          ForEach(viewModel.queue.enumerated(), id: \.element.id) { index, item in
            // A tap gesture, not a Button: a button in a Mac List row takes
            // the mouse-down that drag-to-reorder starts from. The traits
            // and action give VoiceOver what a Button would.
            MacQueueRow(item: item)
              .contentShape(Rectangle())
              .onTapGesture {
                viewModel.skipToQueueItem(at: index)
              }
              .accessibilityAddTraits(.isButton)
              .accessibilityAction { viewModel.skipToQueueItem(at: index) }
              .contextMenu {
                Button("Play", systemImage: "play") {
                  viewModel.skipToQueueItem(at: index)
                }
                if let episode = item.episode {
                  Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    AudioManager.shared.playNext(episode)
                  }
                }
                Divider()
                Button("Remove from Queue", systemImage: "trash", role: .destructive) {
                  viewModel.removeFromQueue(at: index)
                }
              }
              .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                  viewModel.removeFromQueue(at: index)
                } label: {
                  Label("Remove", systemImage: "trash")
                }
              }
          }
          .onMove(perform: viewModel.moveInQueue)
        }
        .listStyle(.plain)
      }
    }
  }
}

// MARK: - Queue Row

private struct MacQueueRow: View {
  let item: QueueItem

  var body: some View {
    HStack(spacing: 12) {
      CachedArtworkImage(urlString: item.imageURL, size: 44, cornerRadius: 6)

      VStack(alignment: .leading, spacing: 2) {
        Text(item.title)
          .font(.subheadline)
          .lineLimit(1)

        HStack(spacing: 4) {
          if let date = item.episode?.pubDate {
            Text(date, format: .dateTime.month().day())
          }
          if let dur = item.episode?.duration {
            Text("·")
            Text(Formatters.formatPlaybackTime(TimeInterval(dur)))
          }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
      }

      Spacer()

      Image(systemName: "line.3.horizontal")
        .foregroundStyle(.tertiary)
    }
    .padding(.vertical, 2)
  }
}

#Preview {
  MacExpandedPlayerView()
    .frame(width: 900, height: 600)
}

#endif
