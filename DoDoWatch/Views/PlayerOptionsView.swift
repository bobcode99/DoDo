//
//  PlayerOptionsView.swift
//  DoDoWatch
//

import SwiftData
import SwiftUI

struct PlayerOptionsView: View {
  /// Output and speed belong to the watch's own player; while the iPhone is
  /// playing they would describe audio nobody is hearing.
  let showsWatchControls: Bool

  @Environment(\.dismiss) private var dismiss
  @State private var player = WatchAudioPlayer.shared
  @State private var session = WatchSessionManager.shared

  var body: some View {
    NavigationStack {
      List {
        if showsWatchControls {
          if session.isReachable {
            Button(action: playOnPhone) {
              ActionLabel("Play on iPhone", systemImage: "iphone")
            }
          }
        }

        NavigationLink {
          PlayingNextList { dismiss() }
        } label: {
          ActionLabel("Up Next", systemImage: "list.bullet")
        }

        NavigationLink {
          TranscriptView()
        } label: {
          ActionLabel("Transcript", systemImage: "captions.bubble")
        }

        if showsWatchControls {
          Section {
            SpeedControl()
          } footer: {
            Text("For headphones or speakers, use the AirPlay button on the player.")
          }
        }
      }
    }
  }

  private func playOnPhone() {
    guard let episode = player.episode else { return }
    let player = player
    session.handOff(episode.playbackEpisode, at: player.currentTime) { player.stop() }
    dismiss()
  }
}

private struct SpeedControl: View {
  @State private var player = WatchAudioPlayer.shared

  private var rates: [Float] { WatchAudioPlayer.supportedRates }
  private var index: Int { rates.firstIndex(of: player.rate) ?? rates.firstIndex(of: 1) ?? 0 }

  var body: some View {
    HStack(spacing: 0) {
      Button { step(-1) } label: {
        Image(systemName: "tortoise.fill")
          .frame(maxWidth: .infinity, minHeight: 36)
      }
      .disabled(index == 0)

      Text("\(player.rate, format: .number)×")
        .font(.title3)
        .monospacedDigit()
        .frame(maxWidth: .infinity)

      Button { step(1) } label: {
        Image(systemName: "hare.fill")
          .frame(maxWidth: .infinity, minHeight: 36)
      }
      .disabled(index == rates.count - 1)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Playback Speed")
    .accessibilityValue(Text("\(player.rate, format: .number)×"))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: step(1)
      case .decrement: step(-1)
      @unknown default: break
      }
    }
  }

  private func step(_ delta: Int) {
    let next = index + delta
    guard rates.indices.contains(next) else { return }
    player.setRate(rates[next])
  }
}

private struct PlayingNextList: View {
  let onPlay: () -> Void

  @Query(sort: \QueueItemModel.position) private var queue: [QueueItemModel]
  @State private var player = WatchAudioPlayer.shared
  @State private var session = WatchSessionManager.shared

  private var playingNext: [WatchPlayableEpisode] {
    let current = player.episode?.progressKey
    return HomeView.merged(queue: queue.map(WatchPlayableEpisode.init(queueItem:)), phoneUpNext: session.upNext)
      .filter { $0.progressKey != current }
  }

  var body: some View {
    List {
      if playingNext.isEmpty {
        Text("Nothing queued.")
          .foregroundStyle(.secondary)
      } else {
        ForEach(playingNext) { episode in
          Button {
            WatchRouter.shared.play(episode)
            onPlay()
          } label: {
            EpisodeRow(episode: episode)
          }
        }
      }
    }
    .navigationTitle("Up Next")
  }
}
