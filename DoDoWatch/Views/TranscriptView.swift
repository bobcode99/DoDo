//
//  TranscriptView.swift
//  DoDoWatch
//
//  The words being spoken, sent by the iPhone, for whichever of the two is playing.
//

import SwiftUI

struct TranscriptView: View {
  @State private var player = WatchAudioPlayer.shared
  @State private var session = WatchSessionManager.shared
  @State private var transcript = WatchTranscript()
  @State private var receivedAt: Date?
  @State private var episodeKey: String?
  @State private var hasAsked = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private func time(at date: Date) -> TimeInterval {
    session.watchIsSource
      ? player.currentTime
      : transcript.phoneTime + date.timeIntervalSince(receivedAt ?? date) * transcript.phoneRate
  }

  var body: some View {
    Group {
      if transcript.lines.isEmpty {
        if !session.isReachable {
          ContentUnavailableView(
            "iPhone Not Nearby", systemImage: "iphone.slash",
            description: Text("The words come from DoDo on your iPhone."))
        } else if episodeKey == nil, hasAsked {
          ContentUnavailableView("Not Playing", systemImage: "captions.bubble")
        } else {
          switch transcript.state {
          case .ready: ProgressView("Listening…")
          case .gettingLanguage: ProgressView("Getting the language on your iPhone…")
          case .noTranscript:
            ContentUnavailableView(
              "No Transcript", systemImage: "captions.bubble",
              description: Text("Make one for this episode on your iPhone."))
          case .failed:
            ContentUnavailableView(
              "No Transcript", systemImage: "captions.bubble",
              description: Text("Open the words in DoDo on your iPhone to see why."))
          case .notAllowed:
            ContentUnavailableView(
              "No Transcript", systemImage: "captions.bubble",
              description: Text("Allow Speech Recognition for DoDo in Settings on your iPhone."))
          }
        }
      } else {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
          lines(activeID: transcript.line(at: time(at: timeline.date))?.id)
        }
      }
    }
    .navigationTitle("Transcript")
    .task(refresh)
  }

  private func lines(activeID: TimeInterval?) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          ForEach(transcript.lines) { line in
            Button { seek(to: line.start) } label: {
              Text(line.text)
                .font(.headline)
                .foregroundStyle(line.id == activeID ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(line.id == activeID ? .isSelected : [])
          }
        }
      }
      // The first line too: each answer drops lines at the top, which moves the rest.
      .onChange(of: [activeID, transcript.lines.first?.id], initial: true) { old, new in
        // Unwrapped: an optional never matches a row.
        guard let activeID else { return }
        withAnimation(reduceMotion || old == new ? nil : .smooth) { proxy.scrollTo(activeID, anchor: .center) }
      }
    }
  }

  /// Asks every few seconds, so a pause or a jump on the phone shows here too.
  private func refresh() async {
    while !Task.isCancelled {
      let playing: (podcast: String, title: String)? = session.watchIsSource
        ? player.episode.map { ($0.podcastTitle, $0.title) }
        // Empty while the phone plays a song, or nothing.
        : session.nowPlaying.flatMap { $0.episodeTitle.isEmpty ? nil : ($0.podcastTitle, $0.episodeTitle) }
      let key = playing.map { EpisodeKeyUtils.makeKey(podcastTitle: $0.podcast, episodeTitle: $0.title) }
      if key != episodeKey {
        episodeKey = key
        transcript = WatchTranscript()
        receivedAt = nil
      }
      hasAsked = true
      if let playing,
        let answer = await session.transcript(
          podcastTitle: playing.podcast, episodeTitle: playing.title,
          at: session.watchIsSource ? player.currentTime : nil)
      {
        transcript = answer
        receivedAt = .now
      }
      try? await Task.sleep(for: .seconds(3))
    }
  }

  private func seek(to start: TimeInterval) {
    if session.watchIsSource {
      player.seek(to: start)
    } else {
      session.send(.seek(to: start))
      transcript.phoneTime = start
      receivedAt = .now
    }
  }
}
