//
//  NowPlayingButton.swift
//  DoDoWatch
//
//  The corner button every screen carries, as in the system audio apps: a ring
//  for how far into the episode, bars that move while audio plays. Tapping it
//  opens the player from anywhere in the app.
//

import SwiftUI

struct NowPlayingButton: View {
  @State private var router = WatchRouter.shared
  @State private var player = WatchAudioPlayer.shared
  @State private var session = WatchSessionManager.shared

  private var isPlaying: Bool {
    player.isPlaying || session.nowPlaying?.isPlaying == true
  }

  private var progress: Double {
    session.watchIsSource ? player.progress : session.nowPlaying?.progress ?? 0
  }

  var body: some View {
    Button {
      router.isPlayerPresented = true
    } label: {
      ZStack {
        Circle()
          .stroke(.secondary.opacity(0.35), lineWidth: 2)
        Circle()
          .trim(from: 0, to: progress)
          .stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
          .rotationEffect(.degrees(-90))
        Image(systemName: "waveform")
          .font(.system(size: 11, weight: .bold))
          .symbolEffect(.variableColor.iterative, options: .repeating, isActive: isPlaying)
          .foregroundStyle(isPlaying ? .primary : .secondary)
      }
      .frame(width: 24, height: 24)
      .animation(.linear(duration: 1), value: progress)
    }
    .accessibilityLabel("Now Playing")
  }
}

extension View {
  func nowPlayingToolbar() -> some View {
    toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NowPlayingButton()
      }
    }
  }
}
