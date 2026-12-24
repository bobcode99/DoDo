//
//  PodcastContextMenu.swift
//  PodcastAnalyzer
//
//  Reusable context menu for podcast grid cells (Library, Downloads, etc.).
//

import SwiftData
import SwiftUI

struct PodcastContextMenu: ViewModifier {
  let podcast: PodcastInfoModel
  let modelContext: ModelContext
  var onError: ((String) -> Void)?
  var onUnsubscribed: (() -> Void)?

  @State private var showUnsubscribeConfirmation = false
  @State private var showSettingsSheet = false
  @State private var showTranscribeBackfillSheet = false

  func body(content: Content) -> some View {
    content
      .contextMenu { menuItems }
      .sheet(isPresented: $showSettingsSheet) {
        PodcastSettingsView(podcast: podcast)
      }
      .sheet(isPresented: $showTranscribeBackfillSheet) {
        TranscribeBackfillSheet(podcast: podcast.podcastInfo)
      }
      .confirmationDialog(
        "Unsubscribe from Podcast",
        isPresented: $showUnsubscribeConfirmation,
        titleVisibility: .visible
      ) {
        Button("Unsubscribe", role: .destructive) {
          unsubscribePodcast()
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        // `podcast.title`, not `podcast.podcastInfo.title`: this message closure is
        // non-escaping, so it is built on every render of every grid cell — and
        // reading the blob there decodes the whole episode array each time.
        Text("Are you sure you want to unsubscribe from \"\(podcast.title)\"? Downloaded episodes will remain available.")
      }
  }

  @ViewBuilder
  private var menuItems: some View {
    NavigationLink(value: PodcastBrowseRoute(podcastModel: podcast)) {
      Label("View Episodes", systemImage: "list.bullet")
    }

    Divider()

    Button {
      Task {
        await refreshPodcast()
      }
    } label: {
      Label("Refresh", systemImage: "arrow.clockwise")
    }

    Button {
      PlatformClipboard.string = podcast.rssUrl
    } label: {
      Label("Copy RSS URL", systemImage: "doc.on.doc")
    }

    Divider()

    Button {
      showSettingsSheet = true
    } label: {
      Label("Show Settings…", systemImage: "gearshape")
    }

    Button {
      showTranscribeBackfillSheet = true
    } label: {
      Label("Transcribe Episodes…", systemImage: "waveform")
    }

    Divider()

    Button(role: .destructive) {
      showUnsubscribeConfirmation = true
    } label: {
      Label("Unsubscribe", systemImage: "minus.circle")
    }
  }

  private func refreshPodcast() async {
    let rssService = PodcastRssService()
    do {
      let updatedPodcast = try await rssService.fetchPodcast(from: podcast.rssUrl)
      podcast.applyPodcastInfo(updatedPodcast)
      podcast.lastUpdated = Date.now
      podcast.recordFeedSuccess()
      try modelContext.save()
    } catch {
      podcast.recordFeedFailure(error)
      modelContext.saveOrLog()
      onError?("Failed to refresh: \(error.localizedDescription)")
    }
  }

  private func unsubscribePodcast() {
    podcast.setSubscribed(false)
    do {
      try modelContext.save()
      onUnsubscribed?()
    } catch {
      onError?("Failed to unsubscribe: \(error.localizedDescription)")
    }
  }
}

extension View {
  func podcastContextMenu(
    podcast: PodcastInfoModel,
    modelContext: ModelContext,
    onError: ((String) -> Void)? = nil,
    onUnsubscribed: (() -> Void)? = nil
  ) -> some View {
    modifier(PodcastContextMenu(
      podcast: podcast,
      modelContext: modelContext,
      onError: onError,
      onUnsubscribed: onUnsubscribed
    ))
  }
}
