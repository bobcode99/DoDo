//
//  PlayerScreen.swift
//  DoDoWatch
//
//  NowPlayingView picks its own source: whatever plays on the watch or the
//  iPhone, else whatever played last, which may be another app entirely. So it
//  only appears once DoDo is playing; until then DoDo draws its own face.
//

import SwiftUI
import WatchKit

struct PlayerScreen: View {
  @State private var player = WatchAudioPlayer.shared
  @State private var session = WatchSessionManager.shared
  @State private var showOptions = false
  @State private var systemPlayerLatched = false

  private var dodoIsPlaying: Bool {
    player.isPlaying || session.nowPlaying?.isPlaying == true
  }

  var body: some View {
    NavigationStack {
      Group {
        if let message = player.failureMessage {
          ContentUnavailableView(
            "Can't Play",
            systemImage: "exclamationmark.triangle",
            description: Text(message)
          )
        } else if systemPlayerLatched {
          NowPlayingView()
        } else {
          PlayerFace()
        }
      }
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("More", systemImage: "ellipsis") { showOptions = true }
        }
      }
      .sheet(isPresented: $showOptions) {
        PlayerOptionsView(showsWatchControls: session.watchIsSource)
      }
    }
    .onChange(of: dodoIsPlaying, initial: true) {
      if dodoIsPlaying { systemPlayerLatched = true }
    }
    // A half-listened episode is otherwise lost if the user just drops their wrist.
    .onDisappear { player.checkpoint() }
  }
}

private struct PlayerFace: View {
  @State private var player = WatchAudioPlayer.shared

  var body: some View {
    let episode = player.episode
    let canSkip = player.holdsCurrentFile
    VStack(spacing: 4) {
      Group {
        if let imageURL = episode?.imageURL {
          WatchArtwork(urlString: imageURL, size: 84)
        } else {
          Image(systemName: "waveform")
            .font(.largeTitle)
            .foregroundStyle(.secondary)
            .frame(width: 84, height: 84)
            .background(.quaternary, in: .rect(cornerRadius: 84 * 0.22))
            .accessibilityHidden(true)
        }
      }
      .padding(.bottom, 4)

      Text(episode?.title ?? String(localized: "Not Playing"))
        .font(.headline)
        .lineLimit(1)
      if let podcastTitle = episode?.podcastTitle {
        Text(podcastTitle)
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      Spacer(minLength: 0)

      HStack {
        transportButton("Skip Back 15 Seconds", systemImage: "gobackward.15", size: 36, action: player.skipBackward)
          .disabled(!canSkip)
        Spacer()
        transportButton("Play", systemImage: "play.fill", size: 48, action: player.resume)
          .disabled(episode == nil)
        Spacer()
        transportButton("Skip Forward 30 Seconds", systemImage: "goforward.30", size: 36, action: player.skipForward)
          .disabled(!canSkip)
      }
    }
    .padding(.horizontal, 4)
  }

  private func transportButton(
    _ label: LocalizedStringKey, systemImage: String, size: CGFloat, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.system(size: size * 0.45, weight: .semibold))
        .frame(width: size, height: size)
        .background(.quaternary, in: .circle)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(label))
  }
}
